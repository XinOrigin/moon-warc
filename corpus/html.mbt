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
  c == 32 || (c >= 9 && c <= 13)
}

///|
fn is_ascii_alpha_code(c : Int32) -> Bool {
  (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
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
  let c = ch.to_int()
  (c >= 0 && c < 0x20) || (c >= 0x7F && c <= 0x9F)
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
    let lc = if c >= 65 && c <= 90 { c + 32 } else { c }
    let d = if c >= 48 && c <= 57 {
      c - 48
    } else if hex && lc >= 97 && lc <= 102 {
      lc - 87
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
  if cp == 0x7F || (cp < 0x20 && cp != 9 && cp != 10 && cp != 13) {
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
      for j in (i + 1)..<me {
        let c = raw[j].to_int()
        if c == 59 {
          semi = j
          break
        }
        if c == 38 || c == 60 || c <= 32 {
          break
        }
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
          if dec is Emit(ch) {
            sb.write_char(ch)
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
  let ac = if pos >= src.length() { 0 } else { src[pos].to_int() }
  pos >= src.length() || is_ascii_ws_code(ac) || ac == 62 || ac == 47
}

///|
fn advance_past_gt(src : String, start : Int32) -> Int32 {
  let len = src.length()
  let mut j = start
  while j < len && src[j].to_int() != 62 {
    j = j + 1
  }
  if j < len {
    return j + 1
  }
  len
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
    let ex = match b {
      0xC0..<=0xDF => 2
      0xE0..<=0xEF => 3
      0xF0..<=0xF7 => 4
      _ => 1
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
      if map_win1252_entity(b) is Emit(ch) {
        sb.write_char(ch)
      }
    } else if (b < 0x20 && !is_ascii_ws_code(b)) || b == 0x7F {
      ()
    } else if b.to_char() is Some(ch) {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
pub fn extract_html_text(
  html_bytes : BytesView,
  max_scan_bytes~ : Int32 = 1048576,
  cleaning~ : HtmlCleaning = Off,
) -> ExtractedHtml {
  let em = if max_scan_bytes > 0 { max_scan_bytes } else { 1048576 }
  let off = if has_utf8_bom(html_bytes) { 3 } else { 0 }
  let ub = html_bytes[off:html_bytes.length()]
  let bd = if ub.length() > em { ub[0:align_utf8_cut(ub, em)] } else { ub }
  extract_html_text_from_str(@utf8.decode_lossy(bd), cleaning~)
}

///|
fn extract_html_text_with_charset(
  html_bytes : BytesView,
  charset : String?,
  max_scan_bytes~ : Int32 = 1048576,
  cleaning~ : HtmlCleaning = Off,
) -> ExtractedHtml {
  if !has_utf8_bom(html_bytes) && charset is Some(cs) && is_win1252_charset(cs) {
    let em = if max_scan_bytes > 0 { max_scan_bytes } else { 1048576 }
    let bd = html_bytes[0:html_bytes.length().min(em)]
    return extract_html_text_from_str(decode_win1252_bytes(bd), cleaning~)
  }
  extract_html_text(html_bytes, max_scan_bytes~, cleaning~)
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
fn extract_html_text_from_str(
  src : String,
  cleaning~ : HtmlCleaning = Off,
) -> ExtractedHtml {
  let len = src.length()
  let structural = html_structural(cleaning)
  let link_density = html_link_density(cleaning)
  let out : OutBuf = { sb: StringBuilder(), segs: [], seg_mode: link_density, }
  let stats : TextStats = { total: 0, link: 0, }
  let st : LinkBlockState = { frames: [], intervals: [], page_guard: false, }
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
  let a_stack : Array[Bool] = []
  let mut a_suppress = 0
  let mut prot_depth = 0
  let mut article_depth = 0
  while i < len {
    if !rgt.is_empty() {
      let af = i + 2 + rgt.length()
      if src[i].to_int() == 60 &&
        af <= len &&
        src[i + 1].to_int() == 47 &&
        ascii_match_lower_at(src, i + 2, rgt) &&
        is_tag_boundary_at(src, af) {
        i = advance_past_gt(src, af)
        ts = i
        rgt = ""
      } else {
        i = i + 1
      }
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
      if !ih && !(structural && a_suppress > 0) {
        emit_text(out, src[ts:i], stats, link_density, !a_stack.is_empty())
      }
    }
    if i + 1 >= len {
      if ss.is_empty() {
        ih = false
        if !(structural && a_suppress > 0) {
          emit_view(out, "<"[:], stats, link_density, !a_stack.is_empty())
        }
      }
      ts = len
      break
    }
    let nc = src[i + 1].to_int()
    if nc == 33 &&
      i + 4 <= len &&
      src[i + 2].to_int() == 45 &&
      src[i + 3].to_int() == 45 {
      let start = i + 4
      let j = if start < len && src[start].to_int() == 62 {
        start + 1
      } else if start + 1 < len &&
        src[start].to_int() == 45 &&
        src[start + 1].to_int() == 62 {
        start + 2
      } else {
        let a = src[start:]
          .find("-->")
          .map(fn(k) { start + k + 3 })
          .unwrap_or(len)
        let b = src[start:]
          .find("--!>")
          .map(fn(k) { start + k + 4 })
          .unwrap_or(len)
        a.min(b)
      }
      i = j
      ts = i
      continue
    }
    if nc == 33 && i + 9 <= len && ascii_match_lower_at(src, i, "<![cdata[") {
      let start = i + 9
      let ce = src[start:].find("]]>").map(fn(k) { start + k }).unwrap_or(len)
      if ss.is_empty() && !ih && ce > i + 9 && !(structural && a_suppress > 0) {
        emit_view(out, src[i + 9:ce], stats, link_density, !a_stack.is_empty())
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
        ndq = ndq || q == 34
        nsq = nsq || q == 39
        if fg >= 0 && (q != 0 || !ber) {
          ber = ber || q == 0
          j = fg
        }
      }
      i = if j < len { j + 1 } else { len }
      ts = i
      continue
    }
    if nc == 63 {
      let start = i + 2
      i = match src[start:].find("?>") {
        Some(k) => start + k + 2
        None => advance_past_gt(src, start)
      }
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
        if !ih && !(structural && a_suppress > 0) {
          emit_view(out, "<"[:], stats, link_density, !a_stack.is_empty())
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
      if ast == 3 || ast == 4 {
        if c == (if ast == 3 { 34 } else { 39 }) {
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
      ndq = ndq || ast == 3
      nsq = nsq || ast == 4
      if (ast == 3 || ast == 4) && fg >= 0 {
        j = fg
      } else if fg >= 0 && !ber {
        ber = true
        j = fg
        ast = -1
      }
      if j >= len {
        i = len
        ts = len
        break
      }
    }
    let mut k = j - 1
    while k >= ne && is_ascii_ws_code(src[k].to_int()) {
      k = k - 1
    }
    let sl = ast == 0 && k >= ne && src[k].to_int() == 47
    let sc = !cl &&
      sl &&
      (is_html_void_tag(tn) || is_foreign_self_closing_tag(tn))
    let flags = if structural && !cl && !sc {
      tag_is_hidden(src, ne, j)
    } else {
      false
    }
    i = j + 1
    ts = i
    if ss.is_empty() {
      if tn == "head" && !sc {
        ih = !cl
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
        if re < 0 && !ih {
          ntc = true
        } else {
          let end = if re >= 0 { re } else { len }
          if !td {
            to = finalize_title(decode_view(src[rs:end]))
            td = to is Some(_)
          }
          i = if re >= 0 { ni } else { len }
          ts = i
        }
      }
      continue
    }
    if tn == "textarea" {
      if !cl && !sc && !nta {
        let rs = i
        let (re, ni) = find_tag(src, i, "textarea", true)
        if re >= 0 {
          if ss.is_empty() && !ih && re > rs && !structural {
            emit_text(out, src[rs:re], stats, link_density, !a_stack.is_empty())
          }
          i = ni
          ts = i
        } else {
          nta = true
        }
      }
      continue
    }
    let skip_tag = is_skip_subtree_tag(tn) ||
      (structural && (is_structural_skip_tag(tn) || flags))
    let nested_same = structural &&
      !cl &&
      !sc &&
      !ss.is_empty() &&
      tn == ss[ss.length() - 1]
    if skip_tag || nested_same {
      if !cl && !sc {
        if !is_html_void_tag(tn) {
          ss.push(tn)
        }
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
    if structural && cl && ss.contains(tn) {
      let mut k = ss.length() - 1
      while k >= 0 {
        if ss[k] == tn {
          ss.truncate(k)
          break
        }
        k = k - 1
      }
      continue
    }
    if tn == "math" && ss.is_empty() {
      md += if !cl && !sc { 1 } else if cl && md > 0 { -1 } else { 0 }
    }
    if ss.is_empty() && !ih {
      if structural {
        if !cl && !sc {
          if tn == "a" {
            let sup = prot_depth == 0
            a_stack.push(sup)
            if sup {
              a_suppress += 1
            }
          }
          if is_anchor_protect_tag(tn) {
            prot_depth += 1
          }
          if is_article_main_tag(tn) {
            article_depth += 1
          }
          if link_density {
            if is_link_heading_tag(tn) && a_suppress == 0 {
              link_mark_heading(st)
            }
            if is_link_block_tag(tn) {
              link_push_frame(
                st,
                tn,
                out.segs.length(),
                stats.total,
                stats.link,
                article_depth > 0,
              )
            }
          }
        } else if cl {
          if tn == "a" {
            if !a_stack.is_empty() {
              let sup = a_stack.pop().unwrap()
              if sup {
                a_suppress -= 1
              }
            }
          }
          if is_anchor_protect_tag(tn) && prot_depth > 0 {
            prot_depth -= 1
          }
          if is_article_main_tag(tn) && article_depth > 0 {
            article_depth -= 1
          }
        }
      }
      if !cl && tn == "a" {
        lc = lc + 1
      }
      if is_block_tag(tn) && !(structural && a_suppress > 0) {
        out_nl(out)
      }
      if link_density && cl {
        link_close_frames(st, tn, out.segs.length(), stats.total, stats.link)
      }
    }
  }
  if rgt.is_empty() && ts < len && ss.is_empty() {
    if ih && has_non_ascii_ws(src, ts, len) {
      ih = false
    }
    if !ih && !(structural && a_suppress > 0) {
      emit_text(out, src[ts:len], stats, link_density, !a_stack.is_empty())
    }
  }
  if link_density {
    while !st.frames.is_empty() {
      let f = st.frames.pop().unwrap()
      link_finish_frame(st, f, out.segs.length(), stats.total, stats.link)
    }
  }
  let raw_str = if link_density {
    let sb = StringBuilder()
    let merged : Array[(Int32, Int32)] = if st.page_guard {
      merge_intervals(st.intervals)
    } else {
      []
    }
    let segs = out.segs
    let mut k = 0
    for iv in merged {
      let s = iv.0.max(0).min(segs.length())
      let e = iv.1.max(0).min(segs.length())
      while k < s {
        sb.write_view(segs[k])
        k += 1
      }
      if e > k {
        k = e
      }
    }
    while k < segs.length() {
      sb.write_view(segs[k])
      k += 1
    }
    sb.to_string()
  } else {
    out.sb.to_string()
  }
  let lines = raw_str
    .split("\n")
    .map(fn(part) { collapse_line_whitespace(part.to_owned()) })
    .filter(fn(c) { !c.is_empty() })
    .to_array()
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
