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
fn parse_port(s : String) -> Result[Int32, SurtError] {
  if s.is_empty() {
    return Err(InvalidPort("empty port"))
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
  Ok(acc)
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
        let h = substr(host_port, 0, rb + 1).to_lower()
        let rest_hp = substr(host_port, rb + 1, host_port.length())
        if rest_hp.is_empty() {
          (h, None)
        } else if rest_hp[0].to_int() == 58 {
          match parse_port(substr(rest_hp, 1, rest_hp.length())) {
            Ok(p) => (h, Some(p))
            Err(e) => return Err(e)
          }
        } else {
          return Err(MissingHost)
        }
      }
    }
  } else {
    match host_port.rev_split_once(":") {
      Some((h, p_str)) => {
        let p_owned = p_str.to_owned()
        match parse_port(p_owned) {
          Ok(p) => (h.to_owned().to_lower(), Some(p))
          Err(e) => return Err(e)
        }
      }
      None => (host_port.to_lower(), None)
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
fn percent_encode_surt_component(s : String) -> String {
  let mut needs_escape = false
  for ch in s {
    let code = ch.to_int()
    if code <= 32 || code == 127 {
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
    if code <= 32 || code == 127 {
      sb.write_char('%')
      sb.write_char(hex_upper_nibble((code >> 4) & 0x0f))
      sb.write_char(hex_upper_nibble(code & 0x0f))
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
    if lowercase_decoded && code >= 65 && code <= 90 {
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
      if uri.host.has_prefix("[") {
        sb.write_string(uri.host)
      } else {
        let norm_host = normalize_percent_encoding(
          uri.host,
          lowercase_decoded=true,
        )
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
/// Converts a URI string to canonical SURT form (`com,example,docs)/a/c?a=2&z=1`).
pub fn to_surt(raw : StringView) -> Result[String, SurtError] {
  match parse_uri(raw) {
    Err(e) => Err(e)
    Ok(uri) => {
      let sb = StringBuilder()
      sb.write_string(percent_encode_surt_component(surt_host(uri.host)))
      match uri.port {
        Some(p) =>
          if !is_default_port(uri.scheme, p) {
            sb.write_char(':')
            sb.write_string(p.to_string())
          }
        None => ()
      }
      sb.write_char(')')
      sb.write_string(percent_encode_surt_component(normalize_path(uri.path)))
      match uri.query {
        Some(q) => {
          let sq = sort_query(q)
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
