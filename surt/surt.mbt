///|
/// Errors returned while parsing a URI or computing its SURT key.
#derive(Eq, Debug)
pub(all) enum SurtError {
  EmptyUri
  MissingScheme
  MissingHost
  InvalidPort(String)
}

///|
/// Parsed components of an HTTP/HTTPS/FTP URI.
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
fn is_valid_scheme(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  for i in 0..<s.length() {
    let c = s[i].to_int()
    let is_alpha = (c >= 97 && c <= 122) || (c >= 65 && c <= 90)
    let is_digit = c >= 48 && c <= 57
    let is_extra = c == 43 || c == 45 || c == 46
    if i == 0 {
      if !is_alpha {
        return false
      }
    } else if !(is_alpha || is_digit || is_extra) {
      return false
    }
  }
  true
}

///|
fn parse_port(s : String) -> Result[Int32?, SurtError] {
  if s.is_empty() {
    return Ok(None)
  }
  let mut acc = 0
  for i in 0..<s.length() {
    let c = s[i].to_int()
    if c < 48 || c > 57 {
      return Err(InvalidPort(s))
    }
    acc = acc * 10 + (c - 48)
    if acc > 65535 {
      return Err(InvalidPort(s))
    }
  }
  if acc == 0 {
    return Err(InvalidPort(s))
  }
  Ok(Some(acc))
}

///|
fn find_first_authority_delim(s : String) -> Int32 {
  let len = s.length()
  let mut idx = len
  for i in 0..<len {
    let c = s[i].to_int()
    if c == 47 || c == 63 || c == 35 {
      idx = i
      break
    }
  }
  idx
}

///|
fn substr(s : String, start : Int32, end : Int32) -> String {
  s[start:end].to_owned()
}

///|
/// Parses a URI string into scheme, authority, path, query, and fragment.
pub fn parse_uri(raw : StringView) -> Result[ParsedUri, SurtError] {
  let trimmed = raw.trim().to_owned()
  if trimmed.is_empty() {
    return Err(EmptyUri)
  }
  let (scheme_raw, after_scheme) = match trimmed.split_once("://") {
    Some((s, rest)) => (s.to_owned(), rest.to_owned())
    None => return Err(MissingScheme)
  }
  let scheme = scheme_raw.to_lower()
  if !is_valid_scheme(scheme) {
    return Err(MissingScheme)
  }
  let auth_end = find_first_authority_delim(after_scheme)
  let authority = substr(after_scheme, 0, auth_end)
  let tail = substr(after_scheme, auth_end, after_scheme.length())
  if authority.is_empty() {
    return Err(MissingHost)
  }
  let (userinfo, host_port) = match authority.rev_split_once("@") {
    Some((u, hp)) => (Some(u.to_owned()), hp.to_owned())
    None => (None, authority)
  }
  if host_port.is_empty() {
    return Err(MissingHost)
  }
  let (host, port) = if host_port[0].to_int() == 91 {
    // Bracketed IPv6 literal: [::1] or [::1]:8080
    match host_port.find("]") {
      None => return Err(MissingHost)
      Some(rb) => {
        let inner = substr(host_port, 1, rb)
        let h = match canonicalize_ipv6_literal(inner) {
          Some(canon) => canon
          None => return Err(MissingHost)
        }
        let rest_hp = substr(host_port, rb + 1, host_port.length())
        if rest_hp.is_empty() {
          (h, None)
        } else if rest_hp[0].to_int() == 58 {
          match parse_port(substr(rest_hp, 1, rest_hp.length())) {
            Ok(p) => (h, p)
            Err(e) => return Err(e)
          }
        } else {
          return Err(MissingHost)
        }
      }
    }
  } else {
    match host_port.rev_split_once(":") {
      Some((h_v, p_str)) => {
        let h = h_v.to_owned()
        if h.find(":") is Some(_) ||
          h.find("[") is Some(_) ||
          h.find("]") is Some(_) {
          return Err(MissingHost)
        }
        let p_owned = p_str.to_owned()
        match parse_port(p_owned) {
          Ok(p) => (h.to_lower(), p)
          Err(e) => return Err(e)
        }
      }
      None => {
        if host_port.find("[") is Some(_) || host_port.find("]") is Some(_) {
          return Err(MissingHost)
        }
        (host_port.to_lower(), None)
      }
    }
  }
  if host.is_empty() {
    return Err(MissingHost)
  }
  let (before_frag, fragment) = match tail.split_once("#") {
    Some((bf, f)) => (bf.to_owned(), Some(f.to_owned()))
    None => (tail, None)
  }
  let (path_raw, query) = match before_frag.split_once("?") {
    Some((p, q)) => (p.to_owned(), Some(q.to_owned()))
    None => (before_frag, None)
  }
  let path = if path_raw.is_empty() { "/" } else { path_raw }
  Ok({ scheme, userinfo, host, port, path, query, fragment, })
}

///|
fn normalize_ipv4(host : String) -> String? {
  let parts = host.split(".").collect()
  if parts.length() != 4 {
    return None
  }
  let octets : Array[String] = []
  for part_v in parts {
    let part = part_v.to_owned()
    if part.is_empty() || part.length() > 3 {
      return None
    }
    let mut val = 0
    for i in 0..<part.length() {
      let c = part[i].to_int()
      if c < 48 || c > 57 {
        return None
      }
      val = val * 10 + (c - 48)
    }
    if val > 255 {
      return None
    }
    octets.push(val.to_string())
  }
  Some(octets.join("."))
}

///|
fn is_default_port(scheme : String, port : Int32) -> Bool {
  (scheme == "http" && port == 80) ||
  (scheme == "https" && port == 443) ||
  (scheme == "ftp" && port == 21) ||
  (scheme == "ws" && port == 80) ||
  (scheme == "wss" && port == 443)
}

///|
fn normalize_path(raw_path : String) -> String {
  let segments : Array[String] = []
  let trailing_slash = raw_path.has_suffix("/")
  for seg_v in raw_path.split("/") {
    let seg = seg_v.to_owned()
    if seg.is_empty() || seg == "." {
      continue
    } else if seg == ".." {
      ignore(segments.pop())
    } else {
      segments.push(seg)
    }
  }
  if segments.is_empty() {
    return "/"
  }
  let sb = StringBuilder()
  for seg in segments {
    sb.write_char('/')
    sb.write_string(seg)
  }
  if trailing_slash && !raw_path.has_suffix("/.") && !raw_path.has_suffix("/..") {
    sb.write_char('/')
  }
  sb.to_string()
}

///|
fn surt_host(host : String) -> String {
  let clean = if host.has_suffix(".") && host.length() > 1 {
    substr(host, 0, host.length() - 1)
  } else {
    host
  }
  if clean.has_prefix("[") {
    return clean
  }
  match normalize_ipv4(clean) {
    Some(norm_ip) => return norm_ip
    None => ()
  }
  let labels : Array[String] = []
  for lbl in clean.split(".") {
    let s = lbl.to_owned()
    if !s.is_empty() {
      labels.push(s)
    }
  }
  labels.rev_in_place()
  labels.join(",")
}

///|
fn sort_query(query : String) -> String {
  let params : Array[(String, String, String)] = []
  for part_v in query.split("&") {
    let part = part_v.to_owned()
    if part.is_empty() {
      continue
    }
    let (k, v) = match part.split_once("=") {
      Some((kv, vv)) => (kv.to_owned(), vv.to_owned())
      None => (part, "")
    }
    params.push((k, v, part))
  }
  params.sort_by(fn(a, b) {
    let ck = a.0.lexical_compare(b.0)
    if ck != 0 {
      ck
    } else {
      let cv = a.1.lexical_compare(b.1)
      if cv != 0 {
        cv
      } else {
        a.2.lexical_compare(b.2)
      }
    }
  })
  let rendered : Array[String] = []
  for p in params {
    rendered.push(p.2)
  }
  rendered.join("&")
}

///|
fn hex_upper_nibble(n : Int32) -> Char {
  let v = n & 0x0f
  if v < 10 {
    (48 + v).to_char().unwrap()
  } else {
    (65 + v - 10).to_char().unwrap()
  }
}

///|
fn write_percent_byte(sb : StringBuilder, b : Int32) -> Unit {
  sb.write_char('%')
  sb.write_char(hex_upper_nibble((b >> 4) & 0x0f))
  sb.write_char(hex_upper_nibble(b & 0x0f))
}

///|
fn write_percent_encoded_utf8(sb : StringBuilder, code : Int32) -> Unit {
  if code <= 0x7F {
    write_percent_byte(sb, code)
  } else if code <= 0x7FF {
    write_percent_byte(sb, 0xC0 | ((code >> 6) & 0x1F))
    write_percent_byte(sb, 0x80 | (code & 0x3F))
  } else if code <= 0xFFFF {
    write_percent_byte(sb, 0xE0 | ((code >> 12) & 0x0F))
    write_percent_byte(sb, 0x80 | ((code >> 6) & 0x3F))
    write_percent_byte(sb, 0x80 | (code & 0x3F))
  } else {
    write_percent_byte(sb, 0xF0 | ((code >> 18) & 0x07))
    write_percent_byte(sb, 0x80 | ((code >> 12) & 0x3F))
    write_percent_byte(sb, 0x80 | ((code >> 6) & 0x3F))
    write_percent_byte(sb, 0x80 | (code & 0x3F))
  }
}

///|
fn percent_encode_surt_component(s : String) -> String {
  let mut needs_escape = false
  for ch in s {
    let code = ch.to_int()
    if code <= 32 || code == 127 || code > 127 {
      needs_escape = true
      break
    }
  }
  if !needs_escape {
    return s
  }
  let sb = StringBuilder()
  for ch in s {
    let code = ch.to_int()
    if code <= 32 || code == 127 || code > 127 {
      write_percent_encoded_utf8(sb, code)
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn is_unreserved_byte(b : Int32) -> Bool {
  (b >= 65 && b <= 90) ||
  (b >= 97 && b <= 122) ||
  (b >= 48 && b <= 57) ||
  b == 45 ||
  b == 46 ||
  b == 95 ||
  b == 126
}

///|
fn hex_lower_nibble(n : Int32) -> Char {
  let v = n & 0x0f
  if v < 10 {
    (48 + v).to_char().unwrap()
  } else {
    (97 + v - 10).to_char().unwrap()
  }
}

///|
fn write_hex_u16_lower(sb : StringBuilder, val : Int32) -> Unit {
  if val == 0 {
    sb.write_char('0')
    return
  }
  let mut started = false
  let mut shift = 12
  while shift >= 0 {
    let nib = (val >> shift) & 0x0f
    if nib != 0 || started {
      sb.write_char(hex_lower_nibble(nib))
      started = true
    }
    shift = shift - 4
  }
}

///|
fn parse_ipv4_strict_octets(s : String) -> (Int32, Int32)? {
  let parts = s.split(".").collect()
  if parts.length() != 4 {
    return None
  }
  let octets : Array[Int32] = []
  for part_v in parts {
    let part = part_v.to_owned()
    if part.is_empty() || part.length() > 3 {
      return None
    }
    if part.length() > 1 && part[0].to_int() == 48 {
      return None
    }
    let mut val = 0
    for i in 0..<part.length() {
      let c = part[i].to_int()
      if c < 48 || c > 57 {
        return None
      }
      val = val * 10 + (c - 48)
    }
    if val > 255 {
      return None
    }
    octets.push(val)
  }
  let hi = (octets[0] << 8) | octets[1]
  let lo = (octets[2] << 8) | octets[3]
  Some((hi, lo))
}

///|
fn parse_ipv6_hextet(s : String) -> Int32? {
  if s.is_empty() || s.length() > 4 {
    return None
  }
  let mut val = 0
  for i in 0..<s.length() {
    match decode_hex_nibble(s[i].to_int()) {
      Some(nib) => val = (val << 4) | nib
      None => return None
    }
  }
  Some(val)
}

///|
fn parse_ipv6_side(s : String, allow_ipv4~ : Bool) -> Array[Int32]? {
  let out : Array[Int32] = []
  if s.is_empty() {
    return Some(out)
  }
  if s.has_prefix(":") || s.has_suffix(":") {
    return None
  }
  let parts = s.split(":").collect()
  let n = parts.length()
  for i in 0..<n {
    let seg = parts[i].to_owned()
    if seg.is_empty() {
      return None
    }
    if seg.find(".") is Some(_) {
      if !allow_ipv4 || i != n - 1 {
        return None
      }
      match parse_ipv4_strict_octets(seg) {
        Some((hi, lo)) => {
          out.push(hi)
          out.push(lo)
        }
        None => return None
      }
    } else {
      match parse_ipv6_hextet(seg) {
        Some(v) => out.push(v)
        None => return None
      }
    }
  }
  Some(out)
}

///|
fn canonicalize_ipv6_literal(inner : String) -> String? {
  if inner.is_empty() || inner.find(":::") is Some(_) {
    return None
  }
  let groups : Array[Int32] = []
  match inner.split_once("::") {
    Some((left_v, right_v)) => {
      let left_s = left_v.to_owned()
      let right_s = right_v.to_owned()
      if right_s.find("::") is Some(_) {
        return None
      }
      let left = match parse_ipv6_side(left_s, allow_ipv4=false) {
        Some(g) => g
        None => return None
      }
      let right = match parse_ipv6_side(right_s, allow_ipv4=true) {
        Some(g) => g
        None => return None
      }
      let total = left.length() + right.length()
      if total >= 8 {
        return None
      }
      for g in left {
        groups.push(g)
      }
      let missing = 8 - total
      let mut z = 0
      while z < missing {
        groups.push(0)
        z = z + 1
      }
      for g in right {
        groups.push(g)
      }
    }
    None => {
      let all = match parse_ipv6_side(inner, allow_ipv4=true) {
        Some(g) => g
        None => return None
      }
      if all.length() != 8 {
        return None
      }
      for g in all {
        groups.push(g)
      }
    }
  }
  let mut best_start = -1
  let mut best_len = 0
  let mut cur_start = -1
  let mut cur_len = 0
  for i in 0..<8 {
    if groups[i] == 0 {
      if cur_start == -1 {
        cur_start = i
        cur_len = 1
      } else {
        cur_len = cur_len + 1
      }
      if cur_len > best_len {
        best_start = cur_start
        best_len = cur_len
      }
    } else {
      cur_start = -1
      cur_len = 0
    }
  }
  if best_len < 2 {
    best_start = -1
    best_len = 0
  }
  let sb = StringBuilder()
  sb.write_char('[')
  let mut i = 0
  while i < 8 {
    if i == best_start {
      sb.write_string("::")
      i = i + best_len
      continue
    }
    if i > 0 && !(best_start != -1 && i == best_start + best_len) {
      sb.write_char(':')
    }
    write_hex_u16_lower(sb, groups[i])
    i = i + 1
  }
  sb.write_char(']')
  Some(sb.to_string())
}

///|
fn normalize_host_component(host : String) -> String {
  if host.has_prefix("[") {
    host
  } else {
    normalize_percent_encoding(host, lowercase_decoded=true)
  }
}

///|
fn decode_hex_nibble(c : Int32) -> Int32? {
  if c >= 48 && c <= 57 {
    Some(c - 48)
  } else if c >= 65 && c <= 70 {
    Some(c - 65 + 10)
  } else if c >= 97 && c <= 102 {
    Some(c - 97 + 10)
  } else {
    None
  }
}

///|
fn normalize_percent_encoding(
  s : String,
  lowercase_decoded~ : Bool = false,
) -> String {
  let chars : Array[Char] = []
  for ch in s {
    chars.push(ch)
  }
  let len = chars.length()
  let sb = StringBuilder()
  let mut i = 0
  while i < len {
    let ch = chars[i]
    let code = ch.to_int()
    if code == 37 && i + 2 < len {
      match
        (
          decode_hex_nibble(chars[i + 1].to_int()),
          decode_hex_nibble(chars[i + 2].to_int()),
        ) {
        (Some(hi), Some(lo)) => {
          let byte = (hi << 4) | lo
          if is_unreserved_byte(byte) {
            let out_code = if lowercase_decoded && byte >= 65 && byte <= 90 {
              byte + 32
            } else {
              byte
            }
            sb.write_char(out_code.to_char().unwrap())
          } else {
            sb.write_char('%')
            sb.write_char(hex_upper_nibble(hi))
            sb.write_char(hex_upper_nibble(lo))
          }
          i = i + 3
          continue
        }
        _ => ()
      }
    }
    if code > 127 {
      write_percent_encoded_utf8(sb, code)
    } else if lowercase_decoded && code >= 65 && code <= 90 {
      sb.write_char((code + 32).to_char().unwrap())
    } else {
      sb.write_char(ch)
    }
    i = i + 1
  }
  sb.to_string()
}

///|
fn remove_dot_segments_rfc3986(path : String) -> String {
  if path.is_empty() || path == "/" {
    return "/"
  }
  let body = if path.has_prefix("/") {
    substr(path, 1, path.length())
  } else {
    path
  }
  let parts : Array[String] = []
  for seg_v in body.split("/") {
    parts.push(seg_v.to_owned())
  }
  let out : Array[String] = []
  let n = parts.length()
  for i in 0..<n {
    let seg = parts[i]
    let is_last = i == n - 1
    if seg == "." {
      if is_last {
        out.push("")
      }
    } else if seg == ".." {
      ignore(out.pop())
      if is_last {
        out.push("")
      }
    } else {
      out.push(seg)
    }
  }
  "/" + out.join("/")
}

///|
/// Normalizes a hierarchical URI according to RFC 3986 §6.2.2 / §6.2.3
/// (case-folded scheme and host, normalized IPv4 octets, default port removal,
/// percent-encoding normalization, and dot-segment resolution) while preserving
/// distinct schemes, hosts, queries, and empty path segments.
pub fn normalize_uri(raw : StringView) -> Result[String, SurtError] {
  match parse_uri(raw) {
    Err(e) => Err(e)
    Ok(uri) => {
      let sb = StringBuilder()
      sb.write_string(uri.scheme)
      sb.write_string("://")
      match uri.userinfo {
        Some(u) => {
          sb.write_string(normalize_percent_encoding(u))
          sb.write_char('@')
        }
        None => ()
      }
      let norm_host = normalize_host_component(uri.host)
      if norm_host.has_prefix("[") {
        sb.write_string(norm_host)
      } else {
        match normalize_ipv4(norm_host) {
          Some(ip) => sb.write_string(ip)
          None => sb.write_string(norm_host)
        }
      }
      match uri.port {
        Some(p) =>
          if !is_default_port(uri.scheme, p) {
            sb.write_char(':')
            sb.write_string(p.to_string())
          }
        None => ()
      }
      let norm_path = remove_dot_segments_rfc3986(
        normalize_percent_encoding(uri.path),
      )
      sb.write_string(norm_path)
      match uri.query {
        Some(q) => {
          sb.write_char('?')
          sb.write_string(normalize_percent_encoding(q))
        }
        None => ()
      }
      match uri.fragment {
        Some(f) => {
          sb.write_char('#')
          sb.write_string(normalize_percent_encoding(f))
        }
        None => ()
      }
      Ok(sb.to_string())
    }
  }
}

///|
/// Returns a canonical RFC 3986 equivalence key for any URI string,
/// falling back to scheme lowercasing + percent-encoding normalization for
/// non-hierarchical URIs (e.g. `dns:`, `urn:`).
pub fn canonical_uri(raw : StringView) -> String {
  let trimmed = raw.trim().to_owned()
  match normalize_uri(trimmed) {
    Ok(norm) => norm
    Err(_) =>
      match trimmed.split_once(":") {
        Some((scheme_v, rest_v)) => {
          let scheme = scheme_v.to_owned().to_lower()
          if is_valid_scheme(scheme) {
            scheme + ":" + normalize_percent_encoding(rest_v.to_owned())
          } else {
            trimmed
          }
        }
        None => trimmed
      }
  }
}

///|
/// Reports whether two URI strings are equivalent under RFC 3986 syntax/scheme normalization.
pub fn uris_equivalent(a : StringView, b : StringView) -> Bool {
  let ta = a.trim().to_owned()
  let tb = b.trim().to_owned()
  if ta == tb {
    return true
  }
  canonical_uri(ta) == canonical_uri(tb)
}

///|
/// Canonicalizes non-hierarchical or empty-authority URIs (for example
/// `file:///a/b`, `dns:example.org`, `urn:uuid:ABCD`) into the SURT-like
/// `scheme:path?query` form used by CDXJ indexers.
fn canonicalize_non_hierarchical_surt(
  trimmed : String,
) -> Result[String, SurtError] {
  let (scheme_raw, rest_raw) = match trimmed.split_once(":") {
    Some((s, r)) => (s.to_owned(), r.to_owned())
    None => return Err(MissingScheme)
  }
  let scheme = scheme_raw.to_lower()
  if !is_valid_scheme(scheme) {
    return Err(MissingScheme)
  }
  let mut rest = rest_raw
  if rest.has_prefix("//") {
    rest = rest[2:rest.length()].to_owned()
  }
  let before_frag = match rest.split_once("#") {
    Some((b, _)) => b.to_owned()
    None => rest
  }
  let (path_raw, query_raw) = match before_frag.split_once("?") {
    Some((p, q)) => (p.to_owned(), Some(q.to_owned()))
    None => (before_frag, None)
  }
  let path = percent_encode_surt_component(
    normalize_percent_encoding(path_raw, lowercase_decoded=true),
  )
  let sb = StringBuilder()
  sb.write_string(scheme)
  sb.write_char(':')
  sb.write_string(path)
  match query_raw {
    Some(q) => {
      let norm_q = normalize_percent_encoding(q, lowercase_decoded=true)
      let sq = sort_query(norm_q)
      if !sq.is_empty() {
        sb.write_char('?')
        sb.write_string(percent_encode_surt_component(sq))
      }
    }
    None => ()
  }
  Ok(sb.to_string())
}

///|
/// Converts a URI string to canonical SURT form (`com,example,docs)/a/c?a=2&z=1`).
pub fn to_surt(raw : StringView) -> Result[String, SurtError] {
  match parse_uri(raw) {
    Err(e) => {
      let trimmed = raw.trim().to_owned()
      if trimmed.is_empty() {
        return Err(EmptyUri)
      }
      match e {
        MissingScheme | MissingHost =>
          match trimmed.split_once(":") {
            Some((scheme_raw, _)) => {
              let scheme = scheme_raw.to_owned().to_lower()
              if is_valid_scheme(scheme) &&
                scheme != "http" &&
                scheme != "https" {
                canonicalize_non_hierarchical_surt(trimmed)
              } else {
                Err(e)
              }
            }
            None => Err(e)
          }
        _ => Err(e)
      }
    }
    Ok(uri) => {
      let sb = StringBuilder()
      let norm_host = normalize_host_component(uri.host)
      sb.write_string(percent_encode_surt_component(surt_host(norm_host)))
      match uri.port {
        Some(p) =>
          if !is_default_port(uri.scheme, p) {
            sb.write_char(':')
            sb.write_string(p.to_string())
          }
        None => ()
      }
      sb.write_char(')')
      let norm_path = normalize_path(normalize_percent_encoding(uri.path))
      sb.write_string(percent_encode_surt_component(norm_path))
      match uri.query {
        Some(q) => {
          let sq = sort_query(normalize_percent_encoding(q))
          if !sq.is_empty() {
            sb.write_char('?')
            sb.write_string(percent_encode_surt_component(sq))
          }
        }
        None => ()
      }
      Ok(sb.to_string())
    }
  }
}
