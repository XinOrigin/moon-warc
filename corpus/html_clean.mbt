///|
#derive(Eq, Debug)
pub(all) enum HtmlCleaning {
  Off
  Structural
  StructuralLinkDensity
}

///|
fn html_structural(c : HtmlCleaning) -> Bool {
  c != Off
}

///|
fn html_link_density(c : HtmlCleaning) -> Bool {
  c == StructuralLinkDensity
}

///|
fn ascii_eq_lower_range(
  src : String,
  start : Int32,
  end : Int32,
  needle : String,
) -> Bool {
  end - start == needle.length() && ascii_match_lower_at(src, start, needle)
}

///|
fn trim_ascii_range(src : String, start : Int32, end : Int32) -> (Int32, Int32) {
  let mut s = start
  let mut e = end
  while s < e && is_ascii_ws_code(src[s].to_int()) {
    s += 1
  }
  while e > s && is_ascii_ws_code(src[e - 1].to_int()) {
    e -= 1
  }
  (s, e)
}

///|
fn contains_ci_ws(
  src : String,
  start : Int32,
  end : Int32,
  needle : String,
) -> Bool {
  let n = needle.length()
  let mut k = 0
  let mut i = start
  while i < end {
    let c = src[i].to_int()
    if is_ascii_ws_code(c) {
      i += 1
      continue
    }
    let lc = ascii_lower_code(c)
    if lc == needle[k].to_int() {
      k += 1
      if k == n {
        return true
      }
    } else {
      k = if lc == needle[0].to_int() { 1 } else { 0 }
    }
    i += 1
  }
  false
}

///|
let safe_aria_roles : Array[String] = [
  "navigation", "complementary", "contentinfo", "search", "menu", "dialog", "tooltip",
  "banner",
]

///|
fn role_is_skipped(src : String, start : Int32, end : Int32) -> Bool {
  let (s, e) = trim_ascii_range(src, start, end)
  if s >= e {
    return false
  }
  for r in safe_aria_roles {
    if ascii_eq_lower_range(src, s, e, r) {
      return true
    }
  }
  false
}

///|
fn tag_is_hidden(src : String, start : Int32, end : Int32) -> Bool {
  let mut i = start
  while i < end {
    while i < end {
      let c = src[i].to_int()
      if is_ascii_ws_code(c) || c == 47 {
        i += 1
      } else {
        break
      }
    }
    if i >= end {
      break
    }
    let ns = i
    while i < end {
      let c = src[i].to_int()
      if is_ascii_ws_code(c) || c == 61 || c == 47 || c == 62 {
        break
      }
      i += 1
    }
    let ne = i
    while i < end && is_ascii_ws_code(src[i].to_int()) {
      i += 1
    }
    let mut vs = -1
    let mut ve = -1
    if i < end && src[i].to_int() == 61 {
      i += 1
      while i < end && is_ascii_ws_code(src[i].to_int()) {
        i += 1
      }
      if i < end {
        let q = src[i].to_int()
        if q == 34 || q == 39 {
          i += 1
          vs = i
          while i < end && src[i].to_int() != q {
            i += 1
          }
          ve = i
          if i < end {
            i += 1
          }
        } else {
          vs = i
          while i < end {
            let c = src[i].to_int()
            if is_ascii_ws_code(c) || c == 62 {
              break
            }
            i += 1
          }
          ve = i
        }
      }
    }
    if ne > ns {
      if ascii_eq_lower_range(src, ns, ne, "hidden") {
        return true
      } else if ascii_eq_lower_range(src, ns, ne, "aria-hidden") {
        if vs >= 0 {
          let (s, e) = trim_ascii_range(src, vs, ve)
          if ascii_eq_lower_range(src, s, e, "true") {
            return true
          }
        }
      } else if ascii_eq_lower_range(src, ns, ne, "style") {
        if vs >= 0 &&
          (
            contains_ci_ws(src, vs, ve, "display:none") ||
            contains_ci_ws(src, vs, ve, "visibility:hidden")
          ) {
          return true
        }
      } else if ascii_eq_lower_range(src, ns, ne, "role") {
        if vs >= 0 && role_is_skipped(src, vs, ve) {
          return true
        }
      }
    }
  }
  false
}

///|
fn is_structural_skip_tag(tag : String) -> Bool {
  tag == "button" ||
  tag == "select" ||
  tag == "optgroup" ||
  tag == "option" ||
  tag == "label"
}

///|
fn is_link_block_tag(tag : String) -> Bool {
  tag == "div" ||
  tag == "section" ||
  tag == "ul" ||
  tag == "ol" ||
  tag == "table" ||
  tag == "p" ||
  tag == "li"
}

///|
fn is_anchor_protect_tag(tag : String) -> Bool {
  tag == "p" || tag == "table" || tag == "td" || tag == "th"
}

///|
fn is_link_heading_tag(tag : String) -> Bool {
  tag == "h1" || tag == "h2" || tag == "h3"
}

///|
fn is_article_main_tag(tag : String) -> Bool {
  tag == "article" || tag == "main"
}

///|
priv struct OutBuf {
  sb : StringBuilder
  segs : Array[StringView]
  seg_mode : Bool
}

///|
priv struct TextStats {
  mut total : Int32
  mut link : Int32
}

///|
fn out_view(o : OutBuf, v : StringView) -> Unit {
  if v.length() > 0 {
    if o.seg_mode {
      o.segs.push(v)
    } else {
      o.sb.write_view(v)
    }
  }
}

///|
fn out_nl(o : OutBuf) -> Unit {
  if o.seg_mode {
    o.segs.push("\n"[:])
  } else {
    o.sb.write_char('\n')
  }
}

///|
fn out_text(o : OutBuf, v : StringView) -> Int32 {
  if v.contains_char('&') {
    let s = decode_html_entities(v.to_owned())
    out_view(o, s[:])
    s.length()
  } else {
    out_view(o, v)
    v.length()
  }
}

///|
fn record_emitted_text(
  stats : TextStats,
  n : Int32,
  link_density : Bool,
  in_link : Bool,
) -> Unit {
  if link_density && n > 0 {
    stats.total += n
    if in_link {
      stats.link += n
    }
  }
}

// Text nodes decode HTML entities. CDATA and malformed-tag fragments preserve
// their source view, so the two emission wrappers remain separate.

///|
fn emit_text(
  o : OutBuf,
  v : StringView,
  stats : TextStats,
  link_density : Bool,
  in_link : Bool,
) -> Unit {
  let n = out_text(o, v)
  record_emitted_text(stats, n, link_density, in_link)
}

///|
fn emit_view(
  o : OutBuf,
  v : StringView,
  stats : TextStats,
  link_density : Bool,
  in_link : Bool,
) -> Unit {
  let n = v.length()
  out_view(o, v)
  record_emitted_text(stats, n, link_density, in_link)
}

///|
priv struct LinkBlockFrame {
  tag : String
  seg_start : Int32
  total_start : Int32
  link_start : Int32
  mut has_p20 : Bool
  mut has_h : Bool
  in_article : Bool
}

///|
priv struct LinkBlockState {
  frames : Array[LinkBlockFrame]
  intervals : Array[(Int32, Int32)]
  mut page_guard : Bool
}

///|
fn link_push_frame(
  st : LinkBlockState,
  tag : String,
  seg_start : Int32,
  total : Int32,
  link : Int32,
  in_article : Bool,
) -> Unit {
  st.frames.push({
    tag,
    seg_start,
    total_start: total,
    link_start: link,
    has_p20: false,
    has_h: false,
    in_article,
  })
}

///|
fn link_mark_p20(st : LinkBlockState) -> Unit {
  for i in 0..<st.frames.length() {
    st.frames[i].has_p20 = true
  }
}

///|
fn link_mark_heading(st : LinkBlockState) -> Unit {
  for i in 0..<st.frames.length() {
    st.frames[i].has_h = true
  }
}

///|
fn link_finish_frame(
  st : LinkBlockState,
  f : LinkBlockFrame,
  seg_end : Int32,
  total : Int32,
  link : Int32,
) -> Unit {
  let ft = total - f.total_start
  let fl = link - f.link_start
  let mut has_p20 = f.has_p20
  if f.tag == "p" {
    let nonlink = ft - fl
    if nonlink >= 20 {
      has_p20 = true
      link_mark_p20(st)
    }
    if nonlink >= 30 {
      st.page_guard = true
    }
  }
  if ft > 0 &&
    ft <= 600 &&
    fl * 2 >= ft &&
    !has_p20 &&
    !f.has_h &&
    !f.in_article {
    st.intervals.push((f.seg_start, seg_end))
  }
}

///|
fn link_close_frames(
  st : LinkBlockState,
  tag : String,
  seg_end : Int32,
  total : Int32,
  link : Int32,
) -> Unit {
  let mut k = st.frames.length() - 1
  while k >= 0 {
    if st.frames[k].tag == tag {
      while st.frames.length() > k {
        let f = st.frames.pop().unwrap()
        link_finish_frame(st, f, seg_end, total, link)
      }
      return
    }
    k -= 1
  }
}

///|
fn merge_intervals(ivs : Array[(Int32, Int32)]) -> Array[(Int32, Int32)] {
  if ivs.is_empty() {
    return []
  }
  ivs.sort_by(fn(a, b) { a.0 - b.0 })
  let out : Array[(Int32, Int32)] = []
  let mut cs = ivs[0].0
  let mut ce = ivs[0].1
  for i in 1..<ivs.length() {
    let (s, e) = ivs[i]
    if s <= ce {
      if e > ce {
        ce = e
      }
    } else {
      out.push((cs, ce))
      cs = s
      ce = e
    }
  }
  out.push((cs, ce))
  out
}
