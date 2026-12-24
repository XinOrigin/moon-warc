///|
#derive(Eq, Debug)
pub(all) enum SurtError {
  EmptyUri
  MissingScheme
  MissingHost
  InvalidPort(String)
}

///|
#derive(Eq, Debug)
pub struct ParsedUri {
  scheme : String
  userinfo : String?
  host : String
  port : Int32?
  path : String
  query : String?
  fragment : String?
}

///|
fn valid_scheme(s : String) -> Bool {
  let _ = if s.is_empty() { return false } else { () }
  for i, ch in s.to_array() {
    let c = ch.to_int()
    let alpha = (c >= 97 && c <= 122) || (c >= 65 && c <= 90)
    let digit = c >= 48 && c <= 57
    let ok = alpha || (i > 0 && (digit || c == 43 || c == 45 || c == 46))
    let _ = if !ok { return false } else { () }
  }
  true
}

///|
fn parse_port(s : String) -> Result[Int32?, SurtError] {
  let _ = if s.is_empty() { return Ok(None) } else { () }
  let mut acc = 0
  for ch in s {
    let c = ch.to_int()
    if c < 48 || c > 57 || acc > 6553 || (acc == 6553 && c > 53) {
      return Err(InvalidPort(s))
    }
    acc = acc * 10 + (c - 48)
  }
  return if acc == 0 { Err(InvalidPort(s)) } else { Ok(Some(acc)) }
}

///|
fn substr(s : String, start : Int32, end : Int32) -> String {
  s[start:end].to_owned()
}

///|
fn bad_host(h : String) -> Bool {
  h.find(":") is Some(_) || h.find("[") is Some(_) || h.find("]") is Some(_)
}

///|
pub fn parse_uri(raw : StringView) -> Result[ParsedUri, SurtError] {
  let trimmed = raw.trim().to_owned()
  let _ = if trimmed.is_empty() { return Err(EmptyUri) } else { () }
  let sp = trimmed.split_once("://")
  let _ = if sp is None { return Err(MissingScheme) } else { () }
  let (scheme_raw, after_scheme) = sp.unwrap()
  let scheme = scheme_raw.to_owned().to_lower()
  let _ = if !valid_scheme(scheme) { return Err(MissingScheme) } else { () }
  let after = after_scheme.to_owned()
  let auth_end = after
    .find_by(fn(c) { c == '/' || c == '?' || c == '#' })
    .unwrap_or(after.length())
  let authority = substr(after, 0, auth_end)
  let tail = substr(after, auth_end, after.length())
  let _ = if authority.is_empty() { return Err(MissingHost) } else { () }
  let up = authority.rev_split_once("@")
  let userinfo = up.map(fn(p) { p.0.to_owned() })
  let host_port = up.map(fn(p) { p.1.to_owned() }).unwrap_or(authority)
  let _ = if host_port.is_empty() { return Err(MissingHost) } else { () }
  let (host, port) = if host_port[0].to_int() == 91 {
    let rb = host_port.find("]")
    let _ = if rb is None { return Err(MissingHost) } else { () }
    let rb = rb.unwrap()
    let h = canon_v6(substr(host_port, 1, rb))
    let _ = if h is None { return Err(MissingHost) } else { () }
    let h = h.unwrap()
    let rest_hp = substr(host_port, rb + 1, host_port.length())
    if rest_hp.is_empty() {
      (h, None)
    } else if rest_hp[0].to_int() == 58 {
      let p = parse_port(substr(rest_hp, 1, rest_hp.length()))
      let _ = if p is Err(e) { return Err(e) } else { () }
      (h, p.unwrap())
    } else {
      return Err(MissingHost)
    }
  } else {
    let rp = host_port.rev_split_once(":")
    if rp is Some((h_v, p_str)) {
      let h = h_v.to_owned()
      let _ = if bad_host(h) { return Err(MissingHost) } else { () }
      let p = parse_port(p_str.to_owned())
      let _ = if p is Err(e) { return Err(e) } else { () }
      (h.to_lower(), p.unwrap())
    } else {
      let _ = if bad_host(host_port) { return Err(MissingHost) } else { () }
      (host_port.to_lower(), None)
    }
  }
  let _ = if host.is_empty() { return Err(MissingHost) } else { () }
  let frag = tail.split_once("#")
  let before_frag = if frag is Some(p) { p.0.to_owned() } else { tail }
  let fragment = frag.map(fn(p) { p.1.to_owned() })
  let q = before_frag.split_once("?")
  let path_raw = if q is Some(p) { p.0.to_owned() } else { before_frag }
  let query = q.map(fn(p) { p.1.to_owned() })
  let path = if path_raw.is_empty() { "/" } else { path_raw }
  Ok({ scheme, userinfo, host, port, path, query, fragment, })
}

///|
fn ipv4_octets(host : String, st : Bool) -> Array[Int32]? {
  let parts = host.split(".").collect()
  let _ = if parts.length() != 4 { return None } else { () }
  let out : Array[Int32] = []
  for pv in parts {
    let p = pv.to_owned()
    let _ = if p.is_empty() || p.length() > 3 { return None } else { () }
    let _ = if st && p.length() > 1 && p[0] == '0' { return None } else { () }
    let mut val = 0
    for ch in p {
      let c = ch.to_int()
      let _ = if c < 48 || c > 57 { return None } else { () }
      val = val * 10 + (c - 48)
    }
    let _ = if val > 255 { return None } else { () }
    out.push(val)
  }
  Some(out)
}

///|
fn norm_ipv4(host : String) -> String? {
  ipv4_octets(host, false).map(fn(o) { "\{o[0]}.\{o[1]}.\{o[2]}.\{o[3]}" })
}

///|
fn default_port(scheme : String, port : Int32) -> Bool {
  (scheme == "http" && port == 80) ||
  (scheme == "ws" && port == 80) ||
  (scheme == "https" && port == 443) ||
  (scheme == "wss" && port == 443) ||
  (scheme == "ftp" && port == 21)
}

///|
fn norm_path(p : String) -> String {
  let segs : Array[String] = []
  for sv in p.split("/") {
    let seg = sv.to_owned()
    let _ = if seg.is_empty() || seg == "." { continue } else { () }
    if seg == ".." {
      ignore(segs.pop())
    } else {
      segs.push(seg)
    }
  }
  let _ = if segs.is_empty() { return "/" } else { () }
  let sb = StringBuilder()
  for seg in segs {
    sb.write_char('/')
    sb.write_string(seg)
  }
  let trail = p.has_suffix("/") && !p.has_suffix("/.") && !p.has_suffix("/..")
  let _ = if trail { sb.write_char('/') } else { () }
  sb.to_string()
}

///|
fn surt_host(host : String) -> String {
  let clean = if host.has_suffix(".") && host.length() > 1 {
    substr(host, 0, host.length() - 1)
  } else {
    host
  }
  let _ = if clean.has_prefix("[") { return clean } else { () }
  let _ = if norm_ipv4(clean) is Some(ip) { return ip } else { () }
  clean
  .split(".")
  .filter(fn(l) { !l.is_empty() })
  .map(fn(l) { l.to_owned() })
  .collect()
  .rev()
  .join(",")
}

///|
fn sort_query(query : String) -> String {
  let params : Array[(String, String, String)] = []
  for part_v in query.split("&") {
    let part = part_v.to_owned()
    let _ = if part.is_empty() { continue } else { () }
    let (k, v) = part
      .split_once("=")
      .map(fn(p) { (p.0.to_owned(), p.1.to_owned()) })
      .unwrap_or((part, ""))
    params.push((k, v, part))
  }
  params.sort_by(fn(a, b) {
    let ck = a.0.lexical_compare(b.0)
    let _ = if ck != 0 { return ck } else { () }
    let cv = a.1.lexical_compare(b.1)
    let _ = if cv != 0 { return cv } else { () }
    a.2.lexical_compare(b.2)
  })
  params.map(fn(p) { p.2 }).join("&")
}

///|
fn hex_nib(n : Int32) -> Char {
  "0123456789ABCDEF".get_char(n & 0x0f).unwrap()
}

///|
fn pct_byte(sb : StringBuilder, b : Int32) -> Unit {
  sb.write_char('%')
  sb.write_char(hex_nib((b >> 4) & 0x0f))
  sb.write_char(hex_nib(b & 0x0f))
}

///|
fn pct_utf8(sb : StringBuilder, c : Int32) -> Unit {
  let n = if c <= 0x7F {
    1
  } else if c <= 0x7FF {
    2
  } else if c <= 0xFFFF {
    3
  } else {
    4
  }
  let prefix = [0, 0xC0, 0xE0, 0xF0][n - 1]
  pct_byte(sb, if n == 1 { c } else { prefix | (c >> (6 * (n - 1))) })
  for i in 1..<n {
    pct_byte(sb, 0x80 | ((c >> (6 * (n - 1 - i))) & 0x3F))
  }
}

///|
fn pct_surt(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let code = ch.to_int()
    if code <= 32 || code >= 127 {
      pct_utf8(sb, code)
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn unreserved(b : Int32) -> Bool {
  (b >= 48 && b <= 57) ||
  (b >= 65 && b <= 90) ||
  (b >= 97 && b <= 122) ||
  b == 45 ||
  b == 46 ||
  b == 95 ||
  b == 126
}

///|
fn ipv4_pair(s : String) -> (Int32, Int32)? {
  ipv4_octets(s, true).map(fn(o) { ((o[0] << 8) | o[1], (o[2] << 8) | o[3]) })
}

///|
fn v6_hextet(s : String) -> Int32? {
  let _ = if s.is_empty() || s.length() > 4 { return None } else { () }
  let mut val = 0
  for ch in s {
    let nib = hex_val(ch.to_int())
    let _ = if nib is None { return None } else { () }
    val = (val << 4) | nib.unwrap()
  }
  Some(val)
}

///|
fn v6_side(s : String, allow_ipv4~ : Bool) -> Array[Int32]? {
  let out : Array[Int32] = []
  let _ = if s.is_empty() { return Some(out) } else { () }
  let _ = if s.has_prefix(":") || s.has_suffix(":") { return None } else { () }
  let parts = s.split(":").collect()
  let n = parts.length()
  for i in 0..<n {
    let seg = parts[i].to_owned()
    let _ = if seg.is_empty() { return None } else { () }
    if seg.find(".") is Some(_) {
      let _ = if !allow_ipv4 || i != n - 1 { return None } else { () }
      let pair = ipv4_pair(seg)
      let _ = if pair is None { return None } else { () }
      let (hi, lo) = pair.unwrap()
      out.push(hi)
      out.push(lo)
    } else {
      let h = v6_hextet(seg)
      let _ = if h is None { return None } else { () }
      out.push(h.unwrap())
    }
  }
  Some(out)
}

///|
fn canon_v6(inner : String) -> String? {
  if inner.is_empty() || inner.find(":::") is Some(_) {
    return None
  }
  let groups : Array[Int32] = []
  match inner.split_once("::") {
    Some((left_v, right_v)) => {
      let left_s = left_v.to_owned()
      let right_s = right_v.to_owned()
      let _ = if right_s.find("::") is Some(_) { return None } else { () }
      let left = v6_side(left_s, allow_ipv4=false)
      let _ = if left is None { return None } else { () }
      let right = v6_side(right_s, allow_ipv4=true)
      let _ = if right is None { return None } else { () }
      let left = left.unwrap()
      let right = right.unwrap()
      let total = left.length() + right.length()
      let _ = if total >= 8 { return None } else { () }
      left.each(fn(g) { groups.push(g) })
      ignore(Array::makei(8 - total, fn(_) { groups.push(0) }))
      right.each(fn(g) { groups.push(g) })
    }
    None => {
      let all = v6_side(inner, allow_ipv4=true)
      let _ = if all is None { return None } else { () }
      let all = all.unwrap()
      let _ = if all.length() != 8 { return None } else { () }
      all.each(fn(g) { groups.push(g) })
    }
  }
  let mut bs = -1
  let mut bl = 0
  let mut cur = 0
  for i in 0..<8 {
    let _ = if groups[i] == 0 { cur = cur + 1 } else { cur = 0 }
    let prev = bl
    let _ = if cur > bl { bl = cur } else { () }
    let _ = if bl != prev { bs = i - cur + 1 } else { () }
  }
  let _ = if bl < 2 { bl = 0 } else { () }
  let _ = if bl == 0 { bs = -1 } else { () }
  let sb = StringBuilder()
  sb.write_char('[')
  let mut i = 0
  while i < 8 {
    if i == bs {
      sb.write_string("::")
      i = i + bl
      continue
    }
    let _ = if i > 0 && i != bs + bl { sb.write_char(':') } else { () }
    sb.write_string(groups[i].to_string(radix=16))
    i = i + 1
  }
  sb.write_char(']')
  Some(sb.to_string())
}

///|
fn norm_host(host : String) -> String {
  let _ = if host.has_prefix("[") { return host } else { () }
  norm_pct(host, lc=true)
}

///|
fn hex_val(c : Int32) -> Int32? {
  if c >= 48 && c <= 57 {
    Some(c - 48)
  } else if c >= 65 && c <= 70 {
    Some(c - 55)
  } else if c >= 97 && c <= 102 {
    Some(c - 87)
  } else {
    None
  }
}

///|
fn norm_pct(s : String, lc~ : Bool = false) -> String {
  let cs = s.to_array()
  let len = cs.length()
  let sb = StringBuilder()
  let mut i = 0
  while i < len {
    let ch = cs[i]
    let c = ch.to_int()
    if c == 37 && i + 2 < len {
      let hi = hex_val(cs[i + 1].to_int())
      let lo = hex_val(cs[i + 2].to_int())
      if hi is Some(hi) && lo is Some(lo) {
        let b = (hi << 4) | lo
        if unreserved(b) {
          let o = if lc && b >= 65 && b <= 90 { b + 32 } else { b }
          sb.write_char(o.to_char().unwrap())
        } else {
          sb.write_char('%')
          sb.write_char(hex_nib(hi))
          sb.write_char(hex_nib(lo))
        }
        i = i + 3
        continue
      }
    }
    if c > 127 {
      pct_utf8(sb, c)
    } else if lc && c >= 65 && c <= 90 {
      sb.write_char((c + 32).to_char().unwrap())
    } else {
      sb.write_char(ch)
    }
    i = i + 1
  }
  sb.to_string()
}

///|
fn rm_dots(path : String) -> String {
  let _ = if path.is_empty() || path == "/" { return "/" } else { () }
  let body = if path.has_prefix("/") {
    substr(path, 1, path.length())
  } else {
    path
  }
  let parts = body.split("/").collect()
  let out : Array[String] = []
  let n = parts.length()
  for i in 0..<n {
    let seg = parts[i].to_owned()
    let is_last = i == n - 1
    if seg == "." {
      let _ = if is_last { out.push("") } else { () }
    } else if seg == ".." {
      ignore(out.pop())
      let _ = if is_last { out.push("") } else { () }
    } else {
      out.push(seg)
    }
  }
  "/" + out.join("/")
}

///|
pub fn normalize_uri(raw : StringView) -> Result[String, SurtError] {
  match parse_uri(raw) {
    Err(e) => Err(e)
    Ok(u) => {
      let sb = StringBuilder()
      sb.write_string(u.scheme)
      sb.write_string("://")
      sb.write_string(u.userinfo.map(fn(x) { norm_pct(x) + "@" }).unwrap_or(""))
      let nh = norm_host(u.host)
      if nh.has_prefix("[") {
        sb.write_string(nh)
      } else {
        sb.write_string(norm_ipv4(nh).unwrap_or(nh))
      }
      let _ = if u.port is Some(p) && !default_port(u.scheme, p) {
        sb.write_string(":" + p.to_string())
      } else {
        ()
      }
      sb.write_string(rm_dots(norm_pct(u.path)))
      let _ = if u.query is Some(q) {
        sb.write_string("?" + norm_pct(q))
      } else {
        ()
      }
      let _ = if u.fragment is Some(f) {
        sb.write_string("#" + norm_pct(f))
      } else {
        ()
      }
      Ok(sb.to_string())
    }
  }
}

///|
pub fn canonical_uri(raw : StringView) -> String {
  let trimmed = raw.trim().to_owned()
  let _ = if normalize_uri(trimmed) is Ok(norm) { return norm } else { () }
  let sp = trimmed.split_once(":")
  let _ = if sp is None { return trimmed } else { () }
  let (scheme_v, rest_v) = sp.unwrap()
  let scheme = scheme_v.to_owned().to_lower()
  if valid_scheme(scheme) {
    scheme + ":" + norm_pct(rest_v.to_owned())
  } else {
    trimmed
  }
}

///|
pub fn uris_equivalent(a : StringView, b : StringView) -> Bool {
  let (ta, tb) = (a.trim().to_owned(), b.trim().to_owned())
  let _ = if ta == tb { return true } else { () }
  canonical_uri(ta) == canonical_uri(tb)
}

///|
fn canon_nh(t : String) -> Result[String, SurtError] {
  let sp = t.split_once(":")
  let _ = if sp is None { return Err(MissingScheme) } else { () }
  let (sr, rr) = sp.unwrap()
  let scheme = sr.to_owned().to_lower()
  let _ = if !valid_scheme(scheme) { return Err(MissingScheme) } else { () }
  let mut r = rr.to_owned()
  let _ = if r.has_prefix("//") { r = r[2:r.length()].to_owned() } else { () }
  let bf = r.split_once("#").map(fn(p) { p.0.to_owned() }).unwrap_or(r)
  let q = bf.split_once("?")
  let path_raw = if q is Some(p) { p.0.to_owned() } else { bf }
  let query_raw = q.map(fn(p) { p.1.to_owned() })
  let path = pct_surt(norm_pct(path_raw, lc=true))
  let sb = StringBuilder()
  sb.write_string(scheme)
  sb.write_char(':')
  sb.write_string(path)
  let sq = query_raw
    .map(fn(q) { sort_query(norm_pct(q, lc=true)) })
    .unwrap_or("")
  let _ = if !sq.is_empty() { sb.write_string("?" + pct_surt(sq)) } else { () }
  Ok(sb.to_string())
}

///|
pub fn to_surt(raw : StringView) -> Result[String, SurtError] {
  match parse_uri(raw) {
    Err(e) => {
      let t = raw.trim().to_owned()
      let _ = if t.is_empty() { return Err(EmptyUri) } else { () }
      let _ = if e is InvalidPort(_) { return Err(e) } else { () }
      let sp = t.split_once(":")
      let _ = if sp is None { return Err(e) } else { () }
      let (sr, _) = sp.unwrap()
      let scheme = sr.to_owned().to_lower()
      let _ = if valid_scheme(scheme) && scheme != "http" && scheme != "https" {
        return canon_nh(t)
      } else {
        ()
      }
      Err(e)
    }
    Ok(u) => {
      let sb = StringBuilder()
      let nh = norm_host(u.host)
      sb.write_string(pct_surt(surt_host(nh)))
      let _ = if u.port is Some(p) && !default_port(u.scheme, p) {
        sb.write_string(":" + p.to_string())
      } else {
        ()
      }
      sb.write_char(')')
      sb.write_string(pct_surt(norm_path(norm_pct(u.path))))
      let sq = u.query.map(fn(q) { sort_query(norm_pct(q)) }).unwrap_or("")
      let qs = if sq.is_empty() { "" } else { "?" + pct_surt(sq) }
      sb.write_string(qs)
      Ok(sb.to_string())
    }
  }
}
