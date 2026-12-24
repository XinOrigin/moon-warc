///|
#derive(Eq, Debug)
pub(all) struct ExtractedHtml {
  title : String?
  text : String
  text_length : Int32
  link_count : Int32
  paragraph_count : Int32
}

///|
fn is_ascii_ws_code(c : Int32) -> Bool {
  match c {
    32 | 9 | 10 | 11 | 12 | 13 => true
    _ => false
  }
}

///|
fn is_ascii_alpha_code(c : Int32) -> Bool {
  match c {
    65..<=90 | 97..<=122 => true
    _ => false
  }
}

///|
fn is_tag_name_code(c : Int32) -> Bool {
  match c {
    65..<=90 | 97..<=122 | 48..<=57 | 45 | 58 | 95 => true
    _ => false
  }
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
  let singles = [
    32, 0x85, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF,
  ]
  singles.contains(c) || (c >= 9 && c <= 13) || (c >= 0x2000 && c <= 0x200A)
}

///|
fn is_control_char(ch : Char) -> Bool {
  match ch.to_int() {
    0..<0x20 | 0x7F..<=0x9F => true
    _ => false
  }
}

///|
fn collapse_line_whitespace(raw : String) -> String {
  let sb = StringBuilder()
  let mut ws = true
  for ch in raw {
    if is_ws_char(ch) {
      if !ws {
        sb.write_char(' ')
        ws = true
      }
    } else if !is_control_char(ch) {
      sb.write_char(ch)
      ws = false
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
let win1252 : Array[Int32] = [
  0x20AC, 0, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160,
  0x2039, 0x0152, 0, 0x017D, 0, 0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013,
  0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0, 0x017E, 0x0178,
]

///|
fn map_win1252_entity(cp : Int32) -> NumericDecode {
  if cp < 0x80 || cp > 0x9F {
    return Invalid
  }
  let m = win1252[cp - 0x80]
  if m == 0 {
    return Omit
  }
  match m.to_char() {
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
  let hex = first == 120 || first == 88
  if hex && start + 1 >= end {
    return Invalid
  }
  let mut cp = 0
  for k in (if hex { start + 1 } else { start })..<end {
    let c = raw[k].to_int()
    let d = if c >= 48 && c <= 57 {
      c - 48
    } else if hex && c >= 97 && c <= 102 {
      c - 87
    } else if hex && c >= 65 && c <= 70 {
      c - 55
    } else {
      return Invalid
    }
    if cp > 0x10FFFF {
      return Invalid
    }
    cp = cp * (if hex { 16 } else { 10 }) + d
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
pub fn decode_html_entities(raw : String) -> String {
  let len = raw.length()
  let sb = StringBuilder()
  let mut ss = 0
  let mut i = 0
  while i < len {
    if raw[i].to_int() == 38 {
      let sl = if i + 1 < len && raw[i + 1].to_int() == 35 { 80 } else { 16 }
      let me = if i + sl < len { i + sl } else { len }
      let mut semi = -1
      let mut j = i + 1
      while j < me {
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
        let dec = if i + 2 < semi && raw[i + 1].to_int() == 35 {
          decode_numeric_entity(raw, i + 2, semi)
        } else {
          match decode_named_entity(raw[i + 1:semi].to_owned()) {
            Some(ch) => Emit(ch)
            None => Invalid
          }
        }
        if dec is Emit(_) || dec is Omit {
          if i > ss {
            sb.write_view(raw[ss:i])
          }
          match dec {
            Emit(ch) => sb.write_char(ch)
            _ => ()
          }
          i = semi + 1
          ss = i
          continue
        }
      }
    }
    i = i + 1
  }
  if ss == 0 {
    return raw
  }
  if ss < len {
    sb.write_view(raw[ss:len])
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
fn ascii_match_lower_at(src : String, start : Int32, needle : String) -> Bool {
  let n = needle.length()
  if start < 0 || start + n > src.length() {
    return false
  }
  for k in 0..<n {
    if ascii_lower_code(src[start + k].to_int()) != needle[k].to_int() {
      return false
    }
  }
  true
}

///|
fn is_tag_boundary_at(src : String, pos : Int32) -> Bool {
  if pos >= src.length() {
    return true
  }
  let ac = src[pos].to_int()
  is_ascii_ws_code(ac) || ac == 62 || ac == 47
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
  src[start:end].to_owned().to_lower()
}

///|
fn find_tag(
  src : String,
  from : Int32,
  name : String,
  closing : Bool,
) -> (Int32, Int32) {
  let len = src.length()
  let mut k = from
  while k < len {
    let p = if closing { k + 2 } else { k + 1 }
    if src[k].to_int() == 60 &&
      (!closing || (k + 1 < len && src[k + 1].to_int() == 47)) &&
      p + name.length() <= len &&
      ascii_match_lower_at(src, p, name) &&
      is_tag_boundary_at(src, p + name.length()) {
      return (k, advance_past_gt(src, p + name.length()))
    }
    k = k + 1
  }
  (-1, -1)
}

///|
let raw_text_tags : Array[String] = ["script", "style", "iframe", "noscript"]

///|
fn is_raw_text_tag(tag : String) -> Bool {
  raw_text_tags.contains(tag)
}

///|
let skip_subtree_tags : Array[String] = [
  "template", "svg", "nav", "footer", "aside", "header",
]

///|
fn is_skip_subtree_tag(tag : String) -> Bool {
  skip_subtree_tags.contains(tag)
}

///|
let head_content_tags : Array[String] = [
  "head", "title", "meta", "link", "base", "style", "script", "noscript", "template",
]

///|
fn is_head_content_tag(tag : String) -> Bool {
  head_content_tags.contains(tag)
}

///|
let void_tags : Array[String] = [
  "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param",
  "source", "track", "wbr",
]

///|
fn is_html_void_tag(tag : String) -> Bool {
  void_tags.contains(tag)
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
  skip_stack.contains("svg")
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
let block_tags : Array[String] = [
  "p", "div", "br", "li", "h1", "h2", "h3", "h4", "h5", "h6", "article", "section",
  "main", "tr", "td", "th", "blockquote", "pre", "hr", "dt", "dd", "figcaption",
]

///|
fn is_block_tag(tag : String) -> Bool {
  block_tags.contains(tag)
}

///|
fn finalize_title(decoded_title : String) -> String? {
  let c = collapse_line_whitespace(decoded_title)
  if c.is_empty() {
    None
  } else {
    Some(c)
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
    let ex = if b < 0xC0 {
      1
    } else if b < 0xE0 {
      2
    } else if b < 0xF0 {
      3
    } else if b < 0xF8 {
      4
    } else {
      1
    }
    if ex > 1 && lead + ex > cut {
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
let win1252_charsets : Array[String] = [
  "iso-8859-1", "iso_8859-1", "windows-1252", "cp1252", "latin1", "latin-1",
]

///|
fn is_win1252_charset(charset : String) -> Bool {
  win1252_charsets.contains(charset)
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
pub fn extract_html_text(
  html_bytes : BytesView,
  max_scan_bytes~ : Int32 = 1048576,
) -> ExtractedHtml {
  let em = if max_scan_bytes > 0 { max_scan_bytes } else { 1048576 }
  let ub = if has_utf8_bom(html_bytes) {
    html_bytes[3:html_bytes.length()]
  } else {
    html_bytes
  }
  let bd = if ub.length() > em { ub[0:align_utf8_cut(ub, em)] } else { ub }
  extract_html_text_from_str(@utf8.decode_lossy(bd))
}

///|
fn extract_html_text_with_charset(
  html_bytes : BytesView,
  charset : String?,
  max_scan_bytes~ : Int32 = 1048576,
) -> ExtractedHtml {
  if !has_utf8_bom(html_bytes) && charset is Some(cs) && is_win1252_charset(cs) {
    let em = if max_scan_bytes > 0 { max_scan_bytes } else { 1048576 }
    let bd = if html_bytes.length() > em {
      html_bytes[0:em]
    } else {
      html_bytes
    }
    return extract_html_text_from_str(decode_win1252_bytes(bd))
  }
  extract_html_text(html_bytes, max_scan_bytes~)
}

///|
fn decode_view(v : StringView) -> String {
  if v.contains_char('&') {
    decode_html_entities(v.to_owned())
  } else {
    v.to_owned()
  }
}

///|
fn extract_html_text_from_str(src : String) -> ExtractedHtml {
  let len = src.length()
  let rt = StringBuilder()
  let mut to : String? = None
  let mut td = false
  let mut ih = false
  let mut rgt = ""
  let ss : Array[String] = []
  let mut md = 0
  let mut lc = 0
  let mut ntc = false
  let mut nta = false
  let mut ndq = false
  let mut nsq = false
  let mut ber = false
  let mut ts = 0
  let mut i = 0
  while i < len {
    if !rgt.is_empty() {
      if src[i].to_int() == 60 &&
        i + 2 + rgt.length() <= len &&
        src[i + 1].to_int() == 47 &&
        ascii_match_lower_at(src, i + 2, rgt) {
        let af = i + 2 + rgt.length()
        if is_tag_boundary_at(src, af) {
          i = advance_past_gt(src, af)
          ts = i
          rgt = ""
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
    if i > ts && ss.is_empty() {
      if ih && has_non_ascii_ws(src, ts, i) {
        ih = false
      }
      if !ih {
        append_decoded_view(rt, src[ts:i])
      }
    }
    if i + 1 >= len {
      if ss.is_empty() {
        ih = false
        rt.write_char('<')
      }
      ts = len
      break
    }
    let nc = src[i + 1].to_int()
    if nc == 33 &&
      i + 4 <= len &&
      src[i + 2].to_int() == 45 &&
      src[i + 3].to_int() == 45 {
      if i + 4 < len && src[i + 4].to_int() == 62 {
        i = i + 5
        ts = i
        continue
      }
      if i + 5 < len && src[i + 4].to_int() == 45 && src[i + 5].to_int() == 62 {
        i = i + 6
        ts = i
        continue
      }
      let mut j = i + 4
      let mut e = len
      while j + 2 < len {
        if src[j].to_int() == 45 &&
          src[j + 1].to_int() == 45 &&
          (
            src[j + 2].to_int() == 62 ||
            (
              j + 3 < len &&
              src[j + 2].to_int() == 33 &&
              src[j + 3].to_int() == 62
            )
          ) {
          e = if src[j + 2].to_int() == 62 { j + 3 } else { j + 4 }
          break
        }
        j = j + 1
      }
      i = e
      ts = i
      continue
    }
    if nc == 33 && i + 9 <= len && ascii_match_lower_at(src, i, "<![cdata[") {
      let mut j = i + 9
      let mut ce = len
      while j + 2 < len {
        if src[j].to_int() == 93 &&
          src[j + 1].to_int() == 93 &&
          src[j + 2].to_int() == 62 {
          ce = j
          break
        }
        j = j + 1
      }
      if ss.is_empty() && !ih && ce > i + 9 {
        rt.write_view(src[i + 9:ce])
      }
      i = if ce < len { ce + 3 } else { len }
      ts = i
      continue
    }
    if nc == 33 {
      let mut j = i + 2
      let mut q = 0
      let mut fg = -1
      while j < len {
        let c = src[j].to_int()
        if c == 62 && fg < 0 {
          fg = j
        }
        if q != 0 {
          if c == q {
            q = 0
          }
        } else if c == 34 && !ndq {
          q = 34
        } else if c == 39 && !nsq {
          q = 39
        } else if c == 62 {
          break
        }
        j = j + 1
      }
      if j >= len {
        if q == 34 {
          ndq = true
        } else if q == 39 {
          nsq = true
        }
        if q != 0 {
          if fg >= 0 {
            j = fg
          }
        } else if fg >= 0 && !ber {
          ber = true
          j = fg
        }
      }
      i = if j < len { j + 1 } else { len }
      ts = i
      continue
    }
    if nc == 63 {
      let mut j = i + 2
      while j + 1 < len && !(src[j].to_int() == 63 && src[j + 1].to_int() == 62) {
        j = j + 1
      }
      i = if j + 1 < len { j + 2 } else { advance_past_gt(src, i + 2) }
      ts = i
      continue
    }
    let cl = nc == 47
    let ns = if cl { i + 2 } else { i + 1 }
    if ns >= len || !is_ascii_alpha_code(src[ns].to_int()) {
      if ss.is_empty() {
        if !cl {
          ih = false
        }
        if !ih {
          rt.write_char('<')
        }
      }
      i = i + 1
      ts = i
      continue
    }
    let mut ne = ns + 1
    while ne < len && is_tag_name_code(src[ne].to_int()) {
      ne = ne + 1
    }
    let tn = read_lower_tag_name(src, ns, ne)
    let mut j = ne
    let mut ast = 0
    let mut fg = -1
    while j < len {
      let c = src[j].to_int()
      if c == 62 && fg < 0 {
        fg = j
      }
      if ast == 3 {
        if c == 34 {
          ast = 0
        }
      } else if ast == 4 {
        if c == 39 {
          ast = 0
        }
      } else if ast == 1 {
        if c == 34 && !ndq {
          ast = 3
        } else if c == 39 && !nsq {
          ast = 4
        } else if c == 62 {
          break
        } else if !is_ascii_ws_code(c) {
          ast = 2
        }
      } else if ast == 2 {
        if c == 62 {
          break
        } else if is_ascii_ws_code(c) {
          ast = 0
        }
      } else if c == 62 {
        break
      } else if c == 61 {
        ast = 1
      }
      j = j + 1
    }
    if j >= len {
      if ast == 3 {
        ndq = true
      } else if ast == 4 {
        nsq = true
      }
      if ast == 3 || ast == 4 {
        if fg >= 0 {
          j = fg
        }
      } else if fg >= 0 && !ber {
        ber = true
        j = fg
        ast = -1
      }
    }
    if j >= len {
      i = len
      ts = len
      break
    }
    let mut k = j - 1
    while k >= ne && is_ascii_ws_code(src[k].to_int()) {
      k = k - 1
    }
    let sl = ast == 0 && k >= ne && src[k].to_int() == 47
    let sc = !cl &&
      sl &&
      (is_html_void_tag(tn) || is_foreign_self_closing_tag(tn))
    i = j + 1
    ts = i
    if ss.is_empty() {
      if tn == "head" {
        if !cl && !sc {
          ih = true
        } else if cl {
          ih = false
        }
      } else if !cl && tn == "body" {
        ih = false
      } else if ih && !cl && !is_head_content_tag(tn) {
        ih = false
      }
    }
    if !cl && !sc && is_raw_text_tag(tn) && !in_foreign_content(ss, md) {
      rgt = tn
      continue
    }
    if tn == "math" && ss.is_empty() {
      if !cl && !sc {
        md = md + 1
      } else if cl && md > 0 {
        md = md - 1
      }
    }
    if tn == "title" {
      if !cl && !sc && ss.is_empty() && (ih || !ntc) {
        let rs = i
        let pair = find_tag(src, i, "title", true)
        let mut re = pair.0
        let mut ni = pair.1
        if re < 0 && ih {
          let (hre, hni) = find_tag(src, i, "head", true)
          let (bre, _) = find_tag(src, i, "body", false)
          if hre >= 0 && (bre < 0 || hre < bre) {
            re = hre
            ni = hni
          } else if bre >= 0 {
            re = bre
            ni = bre
          }
        }
        if re >= 0 {
          if !td {
            to = finalize_title(decode_view(src[rs:re]))
            td = to is Some(_)
          }
          i = ni
          ts = i
        } else if ih {
          if !td {
            to = finalize_title(decode_view(src[rs:len]))
            td = to is Some(_)
          }
          i = len
          ts = len
        } else {
          ntc = true
        }
      }
      continue
    }
    if tn == "textarea" {
      if !cl && !sc && !nta {
        let rs = i
        let (re, ni) = find_tag(src, i, "textarea", true)
        if re >= 0 {
          if ss.is_empty() && !ih && re > rs {
            append_decoded_view(rt, src[rs:re])
          }
          i = ni
          ts = i
        } else {
          nta = true
        }
      }
      continue
    }
    if is_skip_subtree_tag(tn) {
      if !cl && !sc {
        ss.push(tn)
      } else if cl {
        let mut k = ss.length() - 1
        while k >= 0 {
          if ss[k] == tn {
            ss.truncate(k)
            break
          }
          k = k - 1
        }
      }
      continue
    }
    if ss.is_empty() && !ih {
      if !cl && tn == "a" {
        lc = lc + 1
      }
      if is_block_tag(tn) {
        rt.write_char('\n')
      }
    }
  }
  if rgt.is_empty() && ts < len && ss.is_empty() {
    if ih && has_non_ascii_ws(src, ts, len) {
      ih = false
    }
    if !ih {
      append_decoded_view(rt, src[ts:len])
    }
  }
  let raw_str = rt.to_string()
  let lines : Array[String] = []
  for part in raw_str.split("\n") {
    let c = collapse_line_whitespace(part.to_owned())
    if !c.is_empty() {
      lines.push(c)
    }
  }
  let text = lines.join("\n")
  {
    title: to,
    text,
    text_length: text.char_length(),
    link_count: lc,
    paragraph_count: lines.length(),
  }
}

///|
pub fn extract_html_title(
  html_bytes : BytesView,
  max_scan_bytes~ : Int32 = 262144,
) -> String? {
  extract_html_text(html_bytes, max_scan_bytes~).title
}
