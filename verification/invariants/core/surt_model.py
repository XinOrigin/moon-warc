"""Models for surt/surt.mbt implicit invariants."""

from __future__ import annotations

import ipaddress

from checklib import Harness, eq, main_exit, require, rng

UNRESERVED = set(
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
)


def is_valid_scheme(s: str) -> bool:
    if not s:
        return False
    for i, ch in enumerate(s):
        c = ord(ch)
        is_alpha = (97 <= c <= 122) or (65 <= c <= 90)
        is_digit = 48 <= c <= 57
        is_extra = c in (43, 45, 46)
        if i == 0:
            if not is_alpha:
                return False
        elif not (is_alpha or is_digit or is_extra):
            return False
    return True


def parse_port(s: str):
    if s == "":
        return ("Ok", None)
    acc = 0
    for ch in s:
        c = ord(ch)
        if c < 48 or c > 57:
            return ("Err", f"InvalidPort({s})")
        acc = acc * 10 + (c - 48)
        if acc > 65535:
            return ("Err", f"InvalidPort({s})")
    if acc == 0:
        return ("Err", f"InvalidPort({s})")
    return ("Ok", acc)


def find_first_authority_delim(s: str) -> int:
    for i, ch in enumerate(s):
        if ch in "/?#":
            return i
    return len(s)


def parse_uri(raw: str):
    trimmed = raw.strip()
    if not trimmed:
        return ("Err", "EmptyUri")
    if "://" not in trimmed:
        return ("Err", "MissingScheme")
    scheme_raw, after_scheme = trimmed.split("://", 1)
    scheme = scheme_raw.lower()
    if not is_valid_scheme(scheme):
        return ("Err", "MissingScheme")
    auth_end = find_first_authority_delim(after_scheme)
    authority = after_scheme[:auth_end]
    tail = after_scheme[auth_end:]
    if not authority:
        return ("Err", "MissingHost")
    if "@" in authority:
        userinfo, host_port = authority.rsplit("@", 1)
    else:
        userinfo, host_port = None, authority
    if not host_port:
        return ("Err", "MissingHost")
    if host_port[0] == "[":
        rb = host_port.find("]")
        if rb == -1:
            return ("Err", "MissingHost")
        inner = host_port[1:rb]
        canon = canonicalize_ipv6_literal(inner)
        if canon is None:
            return ("Err", "MissingHost")
        rest_hp = host_port[rb + 1 :]
        if rest_hp == "":
            host, port = canon, None
        elif rest_hp[0] == ":":
            res, p = parse_port(rest_hp[1:])
            if res == "Err":
                return ("Err", p)
            host, port = canon, p
        else:
            return ("Err", "MissingHost")
    else:
        if ":" in host_port:
            h_v, p_str = host_port.rsplit(":", 1)
            h = h_v
            if ":" in h or "[" in h or "]" in h:
                return ("Err", "MissingHost")
            res, p = parse_port(p_str)
            if res == "Err":
                return ("Err", p)
            host, port = h.lower(), p
        else:
            if "[" in host_port or "]" in host_port:
                return ("Err", "MissingHost")
            host, port = host_port.lower(), None
    if not host:
        return ("Err", "MissingHost")
    if "#" in tail:
        before_frag, fragment = tail.split("#", 1)
    else:
        before_frag, fragment = tail, None
    if "?" in before_frag:
        path_raw, query = before_frag.split("?", 1)
    else:
        path_raw, query = before_frag, None
    path = "/" if path_raw == "" else path_raw
    return (
        "Ok",
        {
            "scheme": scheme,
            "userinfo": userinfo,
            "host": host,
            "port": port,
            "path": path,
            "query": query,
            "fragment": fragment,
        },
    )


def normalize_ipv4(host: str) -> str | None:
    parts = host.split(".")
    if len(parts) != 4:
        return None
    octets = []
    for part in parts:
        if not part or len(part) > 3:
            return None
        val = 0
        for ch in part:
            c = ord(ch)
            if c < 48 or c > 57:
                return None
            val = val * 10 + (c - 48)
        if val > 255:
            return None
        octets.append(str(val))
    return ".".join(octets)


def is_default_port(scheme: str, port: int) -> bool:
    return (
        (scheme == "http" and port == 80)
        or (scheme == "https" and port == 443)
        or (scheme == "ftp" and port == 21)
        or (scheme == "ws" and port == 80)
        or (scheme == "wss" and port == 443)
    )


def normalize_path(raw_path: str) -> str:
    segments: list[str] = []
    trailing_slash = raw_path.endswith("/")
    for seg in raw_path.split("/"):
        if seg == "" or seg == ".":
            continue
        if seg == "..":
            if segments:
                segments.pop()
        else:
            segments.append(seg)
    if not segments:
        return "/"
    out = "".join("/" + seg for seg in segments)
    if trailing_slash and not raw_path.endswith("/.") and not raw_path.endswith("/.."):
        out += "/"
    return out


def surt_host(host: str) -> str:
    clean = host[:-1] if host.endswith(".") and len(host) > 1 else host
    if clean.startswith("["):
        return clean
    norm = normalize_ipv4(clean)
    if norm is not None:
        return norm
    labels = [lbl for lbl in clean.split(".") if lbl != ""]
    labels.reverse()
    return ",".join(labels)


def sort_query(query: str) -> str:
    params = []
    for part in query.split("&"):
        if part == "":
            continue
        if "=" in part:
            k, v = part.split("=", 1)
        else:
            k, v = part, ""
        params.append((k, v, part))
    params.sort(key=lambda x: (x[0], x[1], x[2]))
    return "&".join(p[2] for p in params)


def hex_upper_nibble(n: int) -> str:
    v = n & 0x0F
    return chr(48 + v) if v < 10 else chr(65 + v - 10)


def write_percent_byte(b: int) -> str:
    return "%" + hex_upper_nibble((b >> 4) & 0x0F) + hex_upper_nibble(b & 0x0F)


def write_percent_encoded_utf8(code: int) -> str:
    if code <= 0x7F:
        return write_percent_byte(code)
    if code <= 0x7FF:
        return write_percent_byte(0xC0 | ((code >> 6) & 0x1F)) + write_percent_byte(
            0x80 | (code & 0x3F)
        )
    if code <= 0xFFFF:
        return (
            write_percent_byte(0xE0 | ((code >> 12) & 0x0F))
            + write_percent_byte(0x80 | ((code >> 6) & 0x3F))
            + write_percent_byte(0x80 | (code & 0x3F))
        )
    return (
        write_percent_byte(0xF0 | ((code >> 18) & 0x07))
        + write_percent_byte(0x80 | ((code >> 12) & 0x3F))
        + write_percent_byte(0x80 | ((code >> 6) & 0x3F))
        + write_percent_byte(0x80 | (code & 0x3F))
    )


def percent_encode_surt_component(s: str) -> str:
    needs_escape = any(ord(ch) <= 32 or ord(ch) == 127 or ord(ch) > 127 for ch in s)
    if not needs_escape:
        return s
    out = []
    for ch in s:
        code = ord(ch)
        if code <= 32 or code == 127 or code > 127:
            out.append(write_percent_encoded_utf8(code))
        else:
            out.append(ch)
    return "".join(out)


def is_unreserved_byte(b: int) -> bool:
    return chr(b) in UNRESERVED if 0 <= b <= 127 else False


def hex_lower_nibble(n: int) -> str:
    v = n & 0x0F
    return chr(48 + v) if v < 10 else chr(97 + v - 10)


def write_hex_u16_lower(val: int) -> str:
    if val == 0:
        return "0"
    out = []
    started = False
    shift = 12
    while shift >= 0:
        nib = (val >> shift) & 0x0F
        if nib != 0 or started:
            out.append(hex_lower_nibble(nib))
            started = True
        shift -= 4
    return "".join(out)


def parse_ipv4_strict_octets(s: str):
    parts = s.split(".")
    if len(parts) != 4:
        return None
    octets = []
    for part in parts:
        if not part or len(part) > 3:
            return None
        if len(part) > 1 and part[0] == "0":
            return None
        val = 0
        for ch in part:
            c = ord(ch)
            if c < 48 or c > 57:
                return None
            val = val * 10 + (c - 48)
        if val > 255:
            return None
        octets.append(val)
    return ((octets[0] << 8) | octets[1], (octets[2] << 8) | octets[3])


def decode_hex_nibble(c: int) -> int | None:
    if 48 <= c <= 57:
        return c - 48
    if 65 <= c <= 70:
        return c - 65 + 10
    if 97 <= c <= 102:
        return c - 97 + 10
    return None


def parse_ipv6_hextet(s: str) -> int | None:
    if not s or len(s) > 4:
        return None
    val = 0
    for ch in s:
        nib = decode_hex_nibble(ord(ch))
        if nib is None:
            return None
        val = (val << 4) | nib
    return val


def parse_ipv6_side(s: str, allow_ipv4: bool):
    out: list[int] = []
    if s == "":
        return out
    if s.startswith(":") or s.endswith(":"):
        return None
    parts = s.split(":")
    n = len(parts)
    for i, seg in enumerate(parts):
        if seg == "":
            return None
        if "." in seg:
            if not allow_ipv4 or i != n - 1:
                return None
            pair = parse_ipv4_strict_octets(seg)
            if pair is None:
                return None
            out.extend(pair)
        else:
            v = parse_ipv6_hextet(seg)
            if v is None:
                return None
            out.append(v)
    return out


def canonicalize_ipv6_literal(inner: str) -> str | None:
    if not inner or ":::" in inner:
        return None
    groups: list[int] = []
    if "::" in inner:
        left_s, right_s = inner.split("::", 1)
        if "::" in right_s:
            return None
        left = parse_ipv6_side(left_s, False)
        right = parse_ipv6_side(right_s, True)
        if left is None or right is None:
            return None
        total = len(left) + len(right)
        if total >= 8:
            return None
        groups = left + [0] * (8 - total) + right
    else:
        all_groups = parse_ipv6_side(inner, True)
        if all_groups is None or len(all_groups) != 8:
            return None
        groups = all_groups
    best_start = -1
    best_len = 0
    cur_start = -1
    cur_len = 0
    for i in range(8):
        if groups[i] == 0:
            if cur_start == -1:
                cur_start = i
                cur_len = 1
            else:
                cur_len += 1
            if cur_len > best_len:
                best_start = cur_start
                best_len = cur_len
        else:
            cur_start = -1
            cur_len = 0
    if best_len < 2:
        best_start = -1
        best_len = 0
    out = ["["]
    i = 0
    while i < 8:
        if i == best_start:
            out.append("::")
            i += best_len
            continue
        if i > 0 and not (best_start != -1 and i == best_start + best_len):
            out.append(":")
        out.append(write_hex_u16_lower(groups[i]))
        i += 1
    out.append("]")
    return "".join(out)


def normalize_percent_encoding(s: str, lowercase_decoded: bool = False) -> str:
    chars = list(s)
    n = len(chars)
    out = []
    i = 0
    while i < n:
        ch = chars[i]
        code = ord(ch)
        if code == 37 and i + 2 < n:
            hi = decode_hex_nibble(ord(chars[i + 1]))
            lo = decode_hex_nibble(ord(chars[i + 2]))
            if hi is not None and lo is not None:
                byte = (hi << 4) | lo
                if is_unreserved_byte(byte):
                    out_code = byte + 32 if lowercase_decoded and 65 <= byte <= 90 else byte
                    out.append(chr(out_code))
                else:
                    out.append("%" + hex_upper_nibble(hi) + hex_upper_nibble(lo))
                i += 3
                continue
        if code > 127:
            out.append(write_percent_encoded_utf8(code))
        elif lowercase_decoded and 65 <= code <= 90:
            out.append(chr(code + 32))
        else:
            out.append(ch)
        i += 1
    return "".join(out)


def normalize_host_component(host: str) -> str:
    if host.startswith("["):
        return host
    return normalize_percent_encoding(host, lowercase_decoded=True)


def remove_dot_segments_rfc3986(path: str) -> str:
    if path == "" or path == "/":
        return "/"
    body = path[1:] if path.startswith("/") else path
    parts = body.split("/")
    out: list[str] = []
    n = len(parts)
    for i, seg in enumerate(parts):
        is_last = i == n - 1
        if seg == ".":
            if is_last:
                out.append("")
        elif seg == "..":
            if out:
                out.pop()
            if is_last:
                out.append("")
        else:
            out.append(seg)
    return "/" + "/".join(out)


def normalize_uri(raw: str):
    res, uri = parse_uri(raw)
    if res == "Err":
        return ("Err", uri)
    out = [uri["scheme"], "://"]
    if uri["userinfo"] is not None:
        out.append(normalize_percent_encoding(uri["userinfo"]))
        out.append("@")
    norm_host = normalize_host_component(uri["host"])
    if norm_host.startswith("["):
        out.append(norm_host)
    else:
        ip = normalize_ipv4(norm_host)
        out.append(ip if ip is not None else norm_host)
    if uri["port"] is not None and not is_default_port(uri["scheme"], uri["port"]):
        out.append(":" + str(uri["port"]))
    out.append(remove_dot_segments_rfc3986(normalize_percent_encoding(uri["path"])))
    if uri["query"] is not None:
        out.append("?" + normalize_percent_encoding(uri["query"]))
    if uri["fragment"] is not None:
        out.append("#" + normalize_percent_encoding(uri["fragment"]))
    return ("Ok", "".join(out))


def canonicalize_non_hierarchical_surt(trimmed: str):
    if ":" not in trimmed:
        return ("Err", "MissingScheme")
    scheme_raw, rest_raw = trimmed.split(":", 1)
    scheme = scheme_raw.lower()
    if not is_valid_scheme(scheme):
        return ("Err", "MissingScheme")
    rest = rest_raw
    if rest.startswith("//"):
        rest = rest[2:]
    before_frag = rest.split("#", 1)[0] if "#" in rest else rest
    if "?" in before_frag:
        path_raw, query_raw = before_frag.split("?", 1)
    else:
        path_raw, query_raw = before_frag, None
    path = percent_encode_surt_component(
        normalize_percent_encoding(path_raw, lowercase_decoded=True)
    )
    out = [scheme, ":", path]
    if query_raw is not None:
        norm_q = normalize_percent_encoding(query_raw, lowercase_decoded=True)
        sq = sort_query(norm_q)
        if sq:
            out.append("?" + percent_encode_surt_component(sq))
    return ("Ok", "".join(out))


def to_surt(raw: str):
    res, uri = parse_uri(raw)
    if res == "Err":
        trimmed = raw.strip()
        if not trimmed:
            return ("Err", "EmptyUri")
        if uri in ("MissingScheme", "MissingHost"):
            if ":" in trimmed:
                scheme_raw, _ = trimmed.split(":", 1)
                scheme = scheme_raw.lower()
                if is_valid_scheme(scheme) and scheme not in ("http", "https"):
                    return canonicalize_non_hierarchical_surt(trimmed)
            return ("Err", uri)
        return ("Err", uri)
    out = [percent_encode_surt_component(surt_host(normalize_host_component(uri["host"])))]
    if uri["port"] is not None and not is_default_port(uri["scheme"], uri["port"]):
        out.append(":" + str(uri["port"]))
    out.append(")")
    norm_path = normalize_path(normalize_percent_encoding(uri["path"]))
    out.append(percent_encode_surt_component(norm_path))
    if uri["query"] is not None:
        sq = sort_query(normalize_percent_encoding(uri["query"]))
        if sq:
            out.append("?" + percent_encode_surt_component(sq))
    return ("Ok", "".join(out))


def canonical_uri(raw: str) -> str:
    trimmed = raw.strip()
    res, norm = normalize_uri(trimmed)
    if res == "Ok":
        return norm
    if ":" in trimmed:
        scheme_v, rest_v = trimmed.split(":", 1)
        scheme = scheme_v.lower()
        if is_valid_scheme(scheme):
            return scheme + ":" + normalize_percent_encoding(rest_v)
    return trimmed


def uris_equivalent(a: str, b: str) -> bool:
    ta, tb = a.strip(), b.strip()
    if ta == tb:
        return True
    return canonical_uri(ta) == canonical_uri(tb)


def check_parse_uri() -> None:
    valid = [
        "https://user@Docs.Example.com:8443/a/b?k=v#frag",
        "HTTP://Example.COM:80",
        "http://192.0.2.10:80/status?b=2&a=1&b=1",
        "http://[::1]:8080/metrics?flag&&k=v",
        "https://example.com/?#only-frag",
        "ftp://files.example.org:21/pub/./warc/../archive.warc",
        "http://localhost:8000/health",
        "https://example.org?page=2#sec",
        "https://example.org/hello world?q=a b&a=1",
        "https://example.org/a\tb?x=1&x=2",
        "https://example.org:",
        "http://[::1]:/",
        "http://[2001:db8::1]:8443/v6",
    ]
    for u in valid:
        res, parsed = parse_uri(u)
        require(res == "Ok", f"valid URI rejected: {u}: {parsed}")
        require(parsed["path"].startswith("/"), f"path not absolute: {u}")
    invalid = [
        "",
        "   ",
        "example.com",
        "http:///missing-host",
        "http://user@/missing-host",
        "http://example.com:99999/",
        "http://example.com:abc/",
        "http://example.com:0/",
        "http://[::1/",
        "http://[:::1]/",
        "http://[1:2:3:4:5:6:7:8:9]/",
        "http://[::ffff:192.0.2.01]/",
        "http://[::ffff:192.0.2.1:80]/",
        "http://[::1]x/",
        "http://a:b:c/",
        "1http://example.com/",
        "http://exa[mple.com/",
        "http://exa]mple.com/",
    ]
    for u in invalid:
        res, parsed = parse_uri(u)
        require(res == "Err", f"invalid URI accepted: {u}: {parsed}")
    res, parsed = parse_uri("https://example.org:")
    require(res == "Ok" and parsed["port"] is None, "empty port should be None")
    res, parsed = parse_uri("http://example.com:65535/")
    require(res == "Ok" and parsed["port"] == 65535, "max port")
    res, parsed = parse_uri("http://example.com:65536/")
    require(res == "Err", "port 65536 accepted")


def check_normalize_uri() -> None:
    cases = [
        (
            "HTTP://Example.COM:80/a/b/c/./../../g?x=%7e1&b=%2f",
            "http://example.com/a/g?x=~1&b=%2F",
        ),
        ("http://example.com/a//b", "http://example.com/a//b"),
        ("http://example.com//", "http://example.com//"),
        ("http://192.000.002.010:80/a", "http://192.0.2.10/a"),
        ("https://example.org./foo", "https://example.org./foo"),
        ("http://example.com/%41%7e%2f", "http://example.com/A~%2F"),
        ("http://example.com/a/./b/../c", "http://example.com/a/c"),
        ("http://example.com/a/b/..", "http://example.com/a/"),
        ("http://example.com/a/b/.", "http://example.com/a/b/"),
        ("http://example.com/..", "http://example.com/"),
        ("http://example.com/../a", "http://example.com/a"),
        ("http://example.com/%C3%A9", "http://example.com/%C3%A9"),
        ("http://example.com/é", "http://example.com/%C3%A9"),
        ("http://example.com/?b=2&a=1", "http://example.com/?b=2&a=1"),
        ("http://example.com/#frag", "http://example.com/#frag"),
        ("http://example.com", "http://example.com/"),
        ("http://user%41@example.com/", "http://userA@example.com/"),
        ("http://example.com:8080/", "http://example.com:8080/"),
        ("https://example.com:443/", "https://example.com/"),
        ("ftp://example.com:21/", "ftp://example.com/"),
        ("ws://example.com:80/", "ws://example.com/"),
        ("wss://example.com:443/", "wss://example.com/"),
    ]
    for raw, expected in cases:
        res, got = normalize_uri(raw)
        eq((res, got), ("Ok", expected), f"normalize_uri({raw})")
    corpus = [
        "HTTP://Example.COM:80/a/b/c/./../../g?x=%7e1&b=%2f",
        "http://example.com/a//b",
        "http://example.com//",
        "http://192.000.002.010:80/a",
        "https://example.org./foo",
        "http://example.com/%41%7e%2f",
        "http://example.com/a/./b/../c",
        "http://example.com/a/b/..",
        "http://example.com/a/b/.",
        "http://example.com/..",
        "http://example.com/../a",
        "http://example.com/%C3%A9",
        "http://example.com/é",
        "http://example.com/?b=2&a=1",
        "http://example.com/#frag",
        "http://example.com",
        "http://user%41@example.com/",
        "http://example.com:8080/",
        "https://example.com:443/",
        "http://[::ffff:192.0.2.1]/",
        "http://[2001:0db8:0:0:0:0:0:1]/",
        "http://example.com/a b?q=x y#f g",
        "dns:Example.COM",
        "urn:isbn:0451450523",
    ]
    for u in corpus:
        res, n1 = normalize_uri(u)
        if res == "Ok":
            res2, n2 = normalize_uri(n1)
            eq((res2, n2), ("Ok", n1), f"normalize_uri idempotence {u}")
            if "/." not in u:
                s1 = to_surt(u)
                s2 = to_surt(n1)
                eq(s2, s1, f"to_surt(normalize_uri({u}))")
    for u in corpus:
        require(uris_equivalent(u, u), f"uris_equivalent reflexive {u}")
    require(uris_equivalent("HTTP://Example.COM:80/a", "http://example.com/a"), "case/default-port equiv")
    require(uris_equivalent("http://example.com/%7e", "http://example.com/~"), "percent equiv")
    require(not uris_equivalent("http://example.com/a//b", "http://example.com/a/b"), "empty segment not equiv")
    require(not uris_equivalent("http://example.com/a", "http://example.com/b"), "different path not equiv")
    require(uris_equivalent("HTTP://Example.COM:80/a", "http://example.com/a") and uris_equivalent("http://example.com/a", "HTTP://Example.COM:80/a"), "symmetry")


def check_sort_query() -> None:
    cases = [
        ("z=1&alpha=2&a=3", "a=3&alpha=2&z=1"),
        ("flag&&k=v", "flag&k=v"),
        ("b=2&a=1&b=1", "a=1&b=1&b=2"),
        ("a&a=", "a&a="),
        ("", ""),
        ("&&&", ""),
        ("k=v=w&k=v", "k=v&k=v=w"),
        ("B=2&a=1", "B=2&a=1"),
    ]
    for raw, expected in cases:
        eq(sort_query(raw), expected, f"sort_query({raw})")
        eq(sort_query(sort_query(raw)), expected, f"sort_query idempotent {raw}")
    r = rng(0x50A7)
    alphabet = "abcXYZ012=&"
    for _ in range(500):
        parts = []
        for _ in range(r.randint(0, 8)):
            parts.append("".join(r.choice(alphabet) for _ in range(r.randint(0, 6))))
        q = "&".join(parts)
        got = sort_query(q)
        expected_parts = []
        for part in q.split("&"):
            if not part:
                continue
            if "=" in part:
                k, v = part.split("=", 1)
            else:
                k, v = part, ""
            expected_parts.append((k, v, part))
        expected_parts.sort(key=lambda x: (x[0], x[1], x[2]))
        eq(got, "&".join(p[2] for p in expected_parts), f"random sort_query({q})")
        eq(sort_query(got), got, f"random sort_query idempotent({q})")


def check_ipv4_and_host() -> None:
    cases = [
        ("192.000.002.010", "192.0.2.10"),
        ("000.000.000.000", "0.0.0.0"),
        ("255.255.255.255", "255.255.255.255"),
        ("1.2.3.4", "1.2.3.4"),
        ("01.2.3.4", "1.2.3.4"),
    ]
    for raw, expected in cases:
        eq(normalize_ipv4(raw), expected, f"normalize_ipv4({raw})")
    for bad in ["1.2.3", "1.2.3.4.5", "1.2.3.256", "1.2.3.", ".1.2.3", "1.2.3.0000", "1.2.3.a", "1.2.3.-1"]:
        require(normalize_ipv4(bad) is None, f"invalid IPv4 accepted: {bad}")
    eq(surt_host(normalize_host_component("Docs.Example.COM")), "com,example,docs", "surt_host labels")
    eq(surt_host("example.com."), "com,example", "surt_host trailing dot")
    eq(surt_host("a..b.com"), "com,b,a", "surt_host empty label")
    eq(surt_host("192.000.002.010"), "192.0.2.10", "surt_host IPv4")
    eq(surt_host("[::1]"), "[::1]", "surt_host IPv6")


def check_ipv6() -> None:
    cases = [
        ("::", "[::]"),
        ("::1", "[::1]"),
        ("0:0:0:0:0:0:0:0", "[::]"),
        ("0:0:0:0:0:0:0:1", "[::1]"),
        ("2001:0db8:0:0:0:0:0:1", "[2001:db8::1]"),
        ("2001:db8:0:0:0:0:0:1", "[2001:db8::1]"),
        ("2001:db8:0:1:1:1:1:1", "[2001:db8:0:1:1:1:1:1]"),
        ("2001:db8::1:0:0:1", "[2001:db8::1:0:0:1]"),
        ("2001:db8:0:0:1:0:0:1", "[2001:db8::1:0:0:1]"),
        ("2001:db8::2:1", "[2001:db8::2:1]"),
        ("1:2:3:4:5:6:7:8", "[1:2:3:4:5:6:7:8]"),
        ("1:2:3:4:5:6:7:0", "[1:2:3:4:5:6:7:0]"),
        ("fe80::1", "[fe80::1]"),
        ("::ffff:192.0.2.1", "[::ffff:c000:201]"),
        ("::ffff:c000:201", "[::ffff:c000:201]"),
        ("::192.0.2.1", "[::c000:201]"),
        ("2001:db8::", "[2001:db8::]"),
    ]
    for raw, expected in cases:
        eq(canonicalize_ipv6_literal(raw), expected, f"canonicalize_ipv6({raw})")
        # Compare non-IPv4-mapped forms with Python's RFC 5952 compressor.
        if "." not in raw and not raw.lower().startswith("::ffff:"):
            py = "[" + ipaddress.IPv6Address(raw).compressed + "]"
            eq(expected, py, f"python ipaddress parity {raw}")
    for bad in [
        "",
        ":",
        ":::",
        "1::2::3",
        "1:2:3:4:5:6:7:8:9",
        "1:2:3:4:5:6:7",
        ":1:2:3:4:5:6:7",
        "1:2:3:4:5:6:7:",
        "1:2:3:4:5:6:7:8::",
        "::1:2:3:4:5:6:7:8",
        "1:2:3:4:5:6:7:8::",
        "::ffff:192.0.2.01",
        "::ffff:192.0.2.256",
        "::ffff:192.0.2",
        "::ffff:192.0.2.1:1",
        "1:2:3:4:5:6:192.0.2.1:8",
        "gggg::1",
        "12345::1",
        "::ffff:192.0.2.1.",
    ]:
        require(canonicalize_ipv6_literal(bad) is None, f"invalid IPv6 accepted: {bad}")


def check_percent_encoding() -> None:
    cases = [
        ("%7e", False, "~"),
        ("%2f", False, "%2F"),
        ("%41", False, "A"),
        ("%41", True, "a"),
        ("%C3%A9", False, "%C3%A9"),
        ("%c3%a9", False, "%C3%A9"),
        ("é", False, "%C3%A9"),
        ("a b", False, "a b"),
        ("%", False, "%"),
        ("%2", False, "%2"),
        ("%zz", False, "%zz"),
        ("%00", False, "%00"),
        ("%7F", False, "%7F"),
        ("%80", False, "%80"),
    ]
    for raw, lower, expected in cases:
        eq(normalize_percent_encoding(raw, lower), expected, f"normalize_percent({raw},{lower})")
    eq(percent_encode_surt_component("a b"), "a%20b", "surt space")
    eq(percent_encode_surt_component("a\tb"), "a%09b", "surt tab")
    eq(percent_encode_surt_component("a\x7fb"), "a%7Fb", "surt DEL")
    eq(percent_encode_surt_component("é"), "%C3%A9", "surt non-ASCII")
    eq(percent_encode_surt_component("😀"), "%F0%9F%98%80", "surt emoji")
    eq(percent_encode_surt_component("a,b)c"), "a,b)c", "surt structural chars unescaped")
    eq(to_surt("https://example.org/hello world?q=a b&a=1"), ("Ok", "org,example)/hello%20world?a=1&q=a%20b"), "to_surt space")
    eq(to_surt("https://example.org/a\tb?x=1&x=2"), ("Ok", "org,example)/a%09b?x=1&x=2"), "to_surt tab")
    eq(to_surt("dns:Example.COM"), ("Ok", "dns:example.com"), "non-hierarchical surt")
    eq(to_surt("mailto:User@Example.COM?b=2&a=1"), ("Ok", "mailto:user@example.com?a=1&b=2"), "non-hierarchical query")
    eq(to_surt("http:///missing-host"), ("Err", "MissingHost"), "missing host")
    eq(to_surt("http://example.com:99999/")[0], "Err", "bad port")


def check_counterexamples(h: Harness) -> None:
    res1, s1 = to_surt("http://a,b.com/")
    res2, s2 = to_surt("http://b.a.com/")
    require(res1 == "Ok" and res2 == "Ok", "comma host parse")
    eq(s1, "com,a,b)/", "comma host SURT")
    eq(s2, "com,a,b)/", "comma collision SURT")
    h.counterexample(
        "surt-host-comma-collision",
        input_desc="http://a,b.com/ vs http://b.a.com/",
        actual=f"both => {s1!r}",
        expected="distinct SURT keys; ',' in a host label must be percent-encoded or rejected",
        invariant="SURT host labels are comma-separated; a raw ',' in a host label must not collide with a different label sequence",
        severity="high",
        source="surt/surt.mbt surt_host / percent_encode_surt_component / to_surt",
        evidence="SURT http://a,b.com/ => com,a,b)/; SURT http://b.a.com/ => com,a,b)/",
    )
    res3, s3 = to_surt("http://a)b.com/")
    require(res3 == "Ok", "paren host parse")
    eq(s3, "com,a)b)/", "paren host SURT")
    h.counterexample(
        "surt-host-paren-ambiguity",
        input_desc="http://a)b.com/",
        actual=f"Ok => {s3!r}",
        expected="')' percent-encoded or rejected; host terminator must be unambiguous",
        invariant="')' terminates the SURT host field, so a raw ')' inside a host label makes the host/path boundary ambiguous",
        severity="medium",
        source="surt/surt.mbt surt_host / percent_encode_surt_component / to_surt",
        evidence="SURT http://a)b.com/ => com,a)b)/",
    )
    res4, s4 = to_surt("http://example.com/a//b")
    res5, s5 = to_surt("http://example.com/a/b")
    res6, s6 = to_surt("http://example.com//")
    res7, s7 = to_surt("http://example.com/")
    res8, n8 = normalize_uri("http://example.com/a//b")
    require(all(r == "Ok" for r in (res4, res5, res6, res7, res8)), "path parse")
    eq(s4, "com,example)/a/b", "double slash SURT")
    eq(s5, "com,example)/a/b", "single slash SURT")
    eq(s6, "com,example)/", "double slash root SURT")
    eq(s7, "com,example)/", "root SURT")
    eq(n8, "http://example.com/a//b", "normalize_uri preserves empty segment")
    h.counterexample(
        "surt-empty-path-segment-collapse",
        input_desc="http://example.com/a//b vs http://example.com/a/b; http://example.com// vs http://example.com/",
        actual=f"to_surt both => {s4!r} / {s7!r}; normalize_uri => {n8!r}",
        expected="distinct SURT keys for distinct RFC 3986 paths (empty path segments are significant), or a documented collapse policy",
        invariant="to_surt must not merge distinct paths while normalize_uri explicitly preserves empty path segments",
        severity="medium",
        source="surt/surt.mbt normalize_path / to_surt vs normalize_uri",
        evidence="SURT http://example.com/a//b => com,example)/a/b; SURT http://example.com/a/b => com,example)/a/b; NORM_DOUBLE=http://example.com/a//b",
    )
    res9, s9 = to_surt("http://[::ffff:192.0.2.1]/")
    res10, n10 = normalize_uri("http://[::ffff:192.0.2.1]/")
    require(res9 == "Ok" and res10 == "Ok", "ipv4-mapped parse")
    eq(s9, "[::ffff:c000:201])/", "ipv4-mapped SURT")
    eq(n10, "http://[::ffff:c000:201]/", "ipv4-mapped normalize_uri")
    h.counterexample(
        "surt-ipv4-mapped-ipv6-hex-only",
        input_desc="http://[::ffff:192.0.2.1]/",
        actual=f"to_surt => {s9!r}; normalize_uri => {n10!r}",
        expected="mixed IPv4 notation [::ffff:192.0.2.1] per RFC 5952 §5 SHOULD",
        invariant="IPv4-mapped IPv6 literals should use dotted-quad mixed notation rather than hex-only",
        severity="low",
        source="surt/surt.mbt canonicalize_ipv6_literal",
        evidence="SURT_V6 http://[::ffff:192.0.2.1]/ => [::ffff:c000:201])/",
    )
    res11, n11 = normalize_uri("http://exa mple.com/a b?q=x y#f g")
    res12, s12 = to_surt("http://exa mple.com/a b?q=x y#f g")
    require(res11 == "Ok" and res12 == "Ok", "raw space parse")
    eq(n11, "http://exa mple.com/a b?q=x y#f g", "normalize_uri raw space")
    eq(s12, "com,exa%20mple)/a%20b?q=x%20y", "to_surt raw space")
    res13, s13 = to_surt("http://example.com/a/b/..")
    res14, n14 = normalize_uri("http://example.com/a/b/..")
    res15, s15 = to_surt(n14) if res14 == "Ok" else ("Err", "")
    res16, s16 = to_surt("http://example.com/a/b/.")
    res17, n17 = normalize_uri("http://example.com/a/b/.")
    res18, s18 = to_surt(n17) if res17 == "Ok" else ("Err", "")
    require(all(r == "Ok" for r in (res13, res14, res15, res16, res17, res18)), "dot segment parse")
    eq(s13, "com,example)/a", "dot-dot SURT")
    eq(n14, "http://example.com/a/", "dot-dot normalize_uri")
    eq(s15, "com,example)/a/", "dot-dot normalized SURT")
    eq(s16, "com,example)/a/b", "dot SURT")
    eq(n17, "http://example.com/a/b/", "dot normalize_uri")
    eq(s18, "com,example)/a/b/", "dot normalized SURT")
    h.counterexample(
        "surt-dot-segment-trailing-slash",
        input_desc="http://example.com/a/b/.. and http://example.com/a/b/.",
        actual=f"to_surt => {s13!r} / {s16!r}; normalize_uri => {n14!r} / {n17!r}; to_surt(normalize_uri) => {s15!r} / {s18!r}",
        expected="to_surt(u) == to_surt(normalize_uri(u)); RFC 3986 remove_dot_segments preserves the trailing slash",
        invariant="to_surt must be congruent with normalize_uri for dot-segment paths ending in '/.' or '/..'",
        severity="medium-low",
        source="surt/surt.mbt normalize_path vs remove_dot_segments_rfc3986",
        evidence="SURT4 http://example.com/a/b/.. => com,example)/a; NORM4 => http://example.com/a/; SURT4 http://example.com/a/b/. => com,example)/a/b; NORM4 => http://example.com/a/b/",
    )
    h.counterexample(
        "surt-normalize-uri-raw-space",
        input_desc="http://exa mple.com/a b?q=x y#f g",
        actual=f"normalize_uri => {n11!r}; to_surt => {s12!r}",
        expected="normalize_uri percent-encodes raw spaces (or rejects invalid URI input)",
        invariant="normalize_uri should produce a valid RFC 3986 URI; raw spaces are not valid URI characters and to_surt already escapes them",
        severity="low-medium",
        source="surt/surt.mbt normalize_uri / normalize_percent_encoding",
        evidence="NORM_SPACE=http://exa mple.com/a b?q=x y#f g; SURT_SPACE=com,exa%20mple)/a%20b?q=x%20y",
    )


def main() -> None:
    h = Harness("surt invariants")
    h.check("parse_uri valid/invalid matrix", check_parse_uri)
    h.check("normalize_uri idempotence + expected canonical forms", check_normalize_uri)
    h.check("sort_query total order + idempotence", check_sort_query)
    h.check("IPv4/host normalization", check_ipv4_and_host)
    h.check("IPv6 RFC 5952 canonicalization + invalid matrix", check_ipv6)
    h.check("percent-encoding and to_surt examples", check_percent_encoding)
    h.check("SURT counterexamples", lambda: check_counterexamples(h))
    main_exit(h)


if __name__ == "__main__":
    main()
