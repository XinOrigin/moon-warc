"""Models for http_payload/http_payload.mbt implicit invariants."""

from __future__ import annotations

from checklib import Harness, eq, main_exit, require, rng

I64_MAX = 9223372036854775807
HTTP_TCHAR = set(
    "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    "!#$%&'*+-.^_`|~"
)
FRAMING_HEADERS = {
    "content-length",
    "transfer-encoding",
    "host",
    "connection",
    "trailer",
    "te",
    "upgrade",
}


def find_header_split(raw: bytes):
    a = raw.find(b"\r\n\r\n")
    b = raw.find(b"\n\n")
    if a != -1 and b != -1:
        return (a, a + 4) if a <= b else (b, b + 2)
    if a != -1:
        return (a, a + 4)
    if b != -1:
        return (b, b + 2)
    return None


def parse_ascii_int(s: str):
    if not s:
        return None
    acc = 0
    for ch in s:
        if not ("0" <= ch <= "9"):
            return None
        acc = acc * 10 + (ord(ch) - 48)
        if acc > 999999:
            return None
    return acc


def trim_header_name_trailing_ws(s: str) -> str:
    return s.rstrip(" \t")


def is_framing_header_name(name: str) -> bool:
    return name.lower() in FRAMING_HEADERS


def is_valid_http_field_value(s: str) -> bool:
    for ch in s:
        c = ord(ch)
        if (c < 32 and c != 9) or c == 127:
            return False
    return True


def is_http_version_token(s: str) -> bool:
    if len(s) != 8 or not s.startswith("HTTP/") or s[6] != ".":
        return False
    return "0" <= s[5] <= "9" and "0" <= s[7] <= "9"


def is_http_tchar(ch: str) -> bool:
    return ch in HTTP_TCHAR


def is_valid_http_field_name(name: str) -> bool:
    return bool(name) and all(is_http_tchar(ch) for ch in name)


def parse_header_lines(lines: list[str]):
    out: list[tuple[str, str]] = []
    for line in lines[1:]:
        if line == "":
            return ("Err", "InvalidHeaderLine: empty line inside HTTP header block")
        if "\r" in line:
            return ("Err", "InvalidHeaderLine: bare CR inside HTTP header line")
        if line.startswith(" ") or line.startswith("\t"):
            if not out:
                return ("Err", f"InvalidHeaderLine({line})")
            prev_k, prev_v = out[-1]
            folded = line.strip()
            if not is_valid_http_field_value(folded):
                return ("Err", f"InvalidHeaderLine({line})")
            if folded == "":
                out[-1] = (prev_k, prev_v)
            elif prev_v == "":
                out[-1] = (prev_k, folded)
            else:
                out[-1] = (prev_k, prev_v + " " + folded)
            continue
        if ":" not in line:
            return ("Err", f"InvalidHeaderLine({line})")
        k, v = line.split(":", 1)
        raw_name = k
        name = trim_header_name_trailing_ws(raw_name)
        if name == "":
            continue
        if len(name) != len(raw_name) and is_framing_header_name(name):
            return ("Err", f"InvalidHeaderLine({line})")
        if not is_valid_http_field_name(name):
            return ("Err", f"InvalidHeaderLine({line})")
        value = v.strip()
        if not is_valid_http_field_value(value):
            return ("Err", f"InvalidHeaderLine({line})")
        out.append((name, value))
    return ("Ok", out)


def split_header_lines(header_bytes: bytes, strip_last_cr: bool) -> list[str]:
    header_str = header_bytes.decode("utf-8", errors="replace")
    raw_lines = header_str.split("\n")
    lines = []
    last_idx = len(raw_lines) - 1
    for i, line_v in enumerate(raw_lines):
        if i < last_idx or strip_last_cr:
            line = line_v[:-1] if line_v.endswith("\r") else line_v
        else:
            line = line_v
        lines.append(line)
    return lines


def parse_single_http_response(raw: bytes):
    split = find_header_split(raw)
    if split is None:
        return ("Err", "MissingHeaderTerminator")
    header_end, body_start = split
    lines = split_header_lines(raw[:header_end], body_start - header_end == 2)
    if not lines or lines[0] == "":
        return ("Err", "InvalidStartLine: empty response start line")
    start = lines[0]
    if "\r" in start:
        return ("Err", f"InvalidStartLine({start})")
    if " " not in start:
        return ("Err", f"InvalidStartLine({start})")
    version, rest1 = start.split(" ", 1)
    rest1 = rest1.lstrip()
    if not is_http_version_token(version):
        return ("Err", f"InvalidStartLine({start})")
    if " " in rest1:
        code_str, reason = rest1.split(" ", 1)
        reason = reason.strip()
    else:
        code_str, reason = rest1, ""
    if not is_valid_http_field_value(reason):
        return ("Err", f"InvalidStartLine({start})")
    if len(code_str) != 3:
        return ("Err", f"InvalidStartLine({start})")
    status_code = parse_ascii_int(code_str)
    if status_code is None or status_code < 100 or status_code > 599:
        return ("Err", f"InvalidStartLine({start})")
    res, headers = parse_header_lines(lines)
    if res == "Err":
        return ("Err", headers)
    body = raw[body_start:]
    return (
        "Ok",
        {
            "version": version,
            "status_code": status_code,
            "reason": reason,
            "headers": headers,
            "body": body,
        },
    )


def starts_with_http_prefix(raw: bytes) -> bool:
    return len(raw) >= 5 and raw[:5] == b"HTTP/"


def parse_http_response(raw: bytes):
    res, cur = parse_single_http_response(raw)
    if res == "Err":
        return ("Err", cur)
    skips = 0
    while (
        100 <= cur["status_code"] <= 199
        and cur["status_code"] != 101
        and skips < 8
        and starts_with_http_prefix(cur["body"])
    ):
        res, nxt = parse_single_http_response(cur["body"])
        if res == "Err":
            return ("Err", nxt)
        cur = nxt
        skips += 1
    return ("Ok", cur)


def parse_http_request(raw: bytes):
    split = find_header_split(raw)
    if split is None:
        return ("Err", "MissingHeaderTerminator")
    header_end, body_start = split
    lines = split_header_lines(raw[:header_end], body_start - header_end == 2)
    if not lines or lines[0] == "":
        return ("Err", "InvalidStartLine: empty request start line")
    start = lines[0]
    if "\r" in start:
        return ("Err", f"InvalidStartLine({start})")
    if " " not in start:
        return ("Err", f"InvalidStartLine({start})")
    method_name, rest1 = start.split(" ", 1)
    rest1 = rest1.lstrip()
    if " " not in rest1:
        return ("Err", f"InvalidStartLine({start})")
    target, version = rest1.split(" ", 1)
    version = version.strip()
    if (
        not is_valid_http_field_name(method_name)
        or target == ""
        or not is_valid_http_field_value(target)
        or not is_http_version_token(version)
    ):
        return ("Err", f"InvalidStartLine({start})")
    res, headers = parse_header_lines(lines)
    if res == "Err":
        return ("Err", headers)
    body = raw[body_start:]
    return (
        "Ok",
        {
            "method_name": method_name,
            "target": target,
            "version": version,
            "headers": headers,
            "body": body,
        },
    )


def header_value(headers, name: str):
    target = name.lower()
    for k, v in headers:
        if k.lower() == target:
            return v
    return None


def content_type_mime(resp: dict):
    ct = header_value(resp["headers"], "content-type")
    if ct is None:
        return None
    mime = ct.split(";", 1)[0].strip() if ";" in ct else ct.strip()
    return mime.lower() if mime else None


def parse_transfer_encoding(headers):
    has_te = False
    chunked_count = 0
    last_coding = ""
    for k, v in headers:
        if k.lower() == "transfer-encoding":
            has_te = True
            lower_val = v.lower()
            saw_part = False
            for part in lower_val.split(","):
                saw_part = True
                token = part.strip()
                if token == "":
                    return ("Err", f"InvalidHeaderLine: empty token in HTTP Transfer-Encoding: {v}")
                if token == "chunked":
                    chunked_count += 1
                    if chunked_count > 1:
                        return ("Err", "InvalidHeaderLine: duplicate chunked token in HTTP Transfer-Encoding")
                last_coding = token
            if not saw_part:
                return ("Err", "InvalidHeaderLine: empty HTTP Transfer-Encoding header")
    if not has_te:
        return ("Ok", "NoTe")
    return ("Ok", "ChunkedTe" if last_coding == "chunked" else "NonChunkedTe")


def headers_have_chunked(headers) -> bool:
    res, kind = parse_transfer_encoding(headers)
    return res == "Ok" and kind == "ChunkedTe"


def is_valid_chunk_ext(ext: str) -> bool:
    for ch in ext:
        c = ord(ch)
        if (c < 32 and c != 9) or c == 127:
            return False
    return True


def parse_hex_size(s: str):
    if ";" in s:
        sz, ext = s.split(";", 1)
        if not is_valid_chunk_ext(ext):
            return ("Err", f"InvalidChunkSize({s})")
        clean = sz
    else:
        clean = s
    if clean == "":
        return ("Err", f"InvalidChunkSize({s})")
    val = 0
    for ch in clean:
        c = ord(ch)
        if "0" <= ch <= "9":
            digit = c - 48
        elif "a" <= ch <= "f":
            digit = c - 97 + 10
        elif "A" <= ch <= "F":
            digit = c - 65 + 10
        else:
            return ("Err", f"InvalidChunkSize({s})")
        if val > 0x07FFFFFF:
            return ("Err", f"InvalidChunkSize({s})")
        val = (val << 4) | digit
    return ("Ok", val)


def decode_chunked(raw: bytes):
    out = bytearray()
    pos = 0
    n = len(raw)
    while True:
        if pos >= n:
            return ("Err", "TruncatedChunkBody")
        rel = raw.find(b"\r\n", pos)
        if rel == -1:
            return ("Err", "MissingChunkCrlf")
        line_end = rel - pos
        size_bytes = raw[pos : pos + line_end]
        for b in size_bytes:
            if (b < 32 and b != 9) or b == 127:
                return ("Err", f"InvalidChunkSize({size_bytes.decode('utf-8', errors='replace')})")
        size_line = size_bytes.decode("utf-8", errors="replace")
        res, chunk_size = parse_hex_size(size_line)
        if res == "Err":
            return ("Err", chunk_size)
        pos = pos + line_end + 2
        if chunk_size == 0:
            while True:
                if n - pos < 2:
                    return ("Err", "TruncatedChunkBody")
                if raw[pos : pos + 2] == b"\r\n":
                    if pos + 2 != n:
                        return ("Err", "InvalidHeaderLine: trailing bytes after chunked body terminator")
                    return ("Ok", bytes(out))
                rel2 = raw.find(b"\r\n", pos)
                if rel2 == -1:
                    return ("Err", "MissingChunkCrlf")
                line_bytes = raw[pos:rel2]
                for b in line_bytes:
                    if b in (13, 10):
                        return ("Err", "InvalidHeaderLine: bare CR/LF inside chunked trailer line")
                trailer_line = line_bytes.decode("utf-8", errors="replace")
                if ":" not in trailer_line:
                    return ("Err", f"InvalidHeaderLine({trailer_line})")
                k, v = trailer_line.split(":", 1)
                if not is_valid_http_field_name(k) or not is_valid_http_field_value(v.strip()):
                    return ("Err", f"InvalidHeaderLine({trailer_line})")
                pos = pos + (rel2 - pos) + 2
        if chunk_size < 0 or n - pos < chunk_size:
            return ("Err", "TruncatedChunkBody")
        out.extend(raw[pos : pos + chunk_size])
        pos += chunk_size
        if n - pos < 2:
            return ("Err", "TruncatedChunkBody")
        if raw[pos : pos + 2] != b"\r\n":
            return ("Err", "MissingChunkCrlf")
        pos += 2


def parse_nonneg_int64_ascii(s: str):
    if not s:
        return None
    acc = 0
    for ch in s:
        if not ("0" <= ch <= "9"):
            return None
        digit = ord(ch) - 48
        if acc > 922337203685477580 or (acc == 922337203685477580 and digit > 7):
            return None
        acc = acc * 10 + digit
    return acc


def parse_http_content_length(headers):
    found = None
    for k, v in headers:
        if k.lower() == "content-length":
            raw_val = v
            saw_part = False
            for part in raw_val.split(","):
                saw_part = True
                token = part.strip()
                n = parse_nonneg_int64_ascii(token)
                if n is None:
                    return ("Err", f"InvalidHeaderLine: invalid HTTP Content-Length: {raw_val}")
                if found is None:
                    found = n
                elif found != n:
                    return ("Err", f"InvalidHeaderLine: conflicting HTTP Content-Length values: {found} vs {n}")
            if not saw_part:
                return ("Err", "InvalidHeaderLine: empty HTTP Content-Length header")
    return ("Ok", found)


def extract_content_length_body(headers, body: bytes):
    res, cl = parse_http_content_length(headers)
    if res == "Err":
        return ("Err", cl)
    if cl is not None and len(body) > cl:
        return ("Ok", body[:cl])
    return ("Ok", body)


def extract_entity_body(resp: dict):
    if resp["status_code"] == 204 or resp["status_code"] == 304 or (100 <= resp["status_code"] < 200):
        return ("Ok", b"")
    res, kind = parse_transfer_encoding(resp["headers"])
    if res == "Err":
        return ("Err", kind)
    if kind == "ChunkedTe":
        return decode_chunked(resp["body"])
    if kind == "NonChunkedTe":
        return ("Ok", resp["body"])
    return extract_content_length_body(resp["headers"], resp["body"])


def extract_request_entity_body(req: dict):
    res, kind = parse_transfer_encoding(req["headers"])
    if res == "Err":
        return ("Err", kind)
    if kind == "ChunkedTe":
        return decode_chunked(req["body"])
    if kind == "NonChunkedTe":
        return ("Err", "InvalidHeaderLine: non-chunked Transfer-Encoding is invalid in HTTP request")
    return extract_content_length_body(req["headers"], req["body"])


def encode_chunked(chunks: list[bytes], trailers: list[tuple[str, str]] | None = None) -> bytes:
    out = bytearray()
    for chunk in chunks:
        out.extend(f"{len(chunk):x}".encode() + b"\r\n" + chunk + b"\r\n")
    out.extend(b"0\r\n")
    for k, v in trailers or []:
        out.extend(f"{k}: {v}\r\n".encode())
    out.extend(b"\r\n")
    return bytes(out)


def check_header_split_and_response() -> None:
    eq(find_header_split(b"HTTP/1.1 200 OK\r\n\r\nbody"), (15, 19), "CRLF split")
    eq(find_header_split(b"HTTP/1.1 200 OK\n\nbody"), (15, 17), "LF split")
    eq(find_header_split(b"a\r\n\r\nb\n\nc"), (1, 5), "earliest CRLF")
    eq(find_header_split(b"a\n\nb\r\n\r\nc"), (1, 3), "earliest LF")
    eq(find_header_split(b"no terminator"), None, "no split")
    raw = b"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nX-A: 1\r\nX-A: 2\r\n\r\nbody\x00\xff"
    res, resp = parse_http_response(raw)
    require(res == "Ok", f"valid response rejected: {resp}")
    eq(resp["version"], "HTTP/1.1", "version")
    eq(resp["status_code"], 200, "status")
    eq(resp["reason"], "OK", "reason")
    eq(resp["headers"], [("Content-Type", "text/html; charset=utf-8"), ("X-A", "1"), ("X-A", "2")], "headers")
    eq(resp["body"], b"body\x00\xff", "binary body")
    eq(content_type_mime(resp), "text/html", "mime")
    eq(header_value(resp["headers"], "x-a"), "1", "header lookup")
    res, resp = parse_http_response(b"HTTP/1.1 200 OK\nX-A: 1\n\nbody")
    require(res == "Ok" and resp["headers"] == [("X-A", "1")] and resp["body"] == b"body", "LF response")
    res, resp = parse_http_response(
        b"HTTP/1.1 200 OK\r\nX-Custom: line1\r\n\tline2\r\n: skipped\r\nP3P : CP=x\r\nX-Tab: a\tb\r\nX-Obs: \xc3\xa9\r\n\r\n"
    )
    require(res == "Ok", f"fold/tolerated headers rejected: {resp}")
    eq(
        resp["headers"],
        [("X-Custom", "line1 line2"), ("P3P", "CP=x"), ("X-Tab", "a\tb"), ("X-Obs", "é")],
        "fold/tolerated headers",
    )
    for raw in [
        b"HTTP/1.1 200 OK\r\nContent-Length : 5\r\n\r\nhello",
        b"HTTP/1.1 200 OK\r\nTransfer-Encoding : chunked\r\n\r\n0\r\n\r\n",
        b"HTTP/1.1 200 OK\r\nHost : x\r\n\r\n",
        b"HTTP/1.1 200 OK\r\nConnection : close\r\n\r\n",
        b"HTTP/1.1 200 OK\r\nTrailer : X\r\n\r\n",
        b"HTTP/1.1 200 OK\r\nTE : trailers\r\n\r\n",
        b"HTTP/1.1 200 OK\r\nUpgrade : h2c\r\n\r\n",
        b"HTTP/1.1 200 OK\r\nX: a\rb\r\n\r\n",
        b"HTTP/1.1 200 OK\r\nX: a\x01b\r\n\r\n",
        b"HTTP/1.1 200 OK\r\nX: a\x7fb\r\n\r\n",
        b"HTTP/1.1 200 OK\r\n leading: x\r\n\r\n",
        b"HTTP/1.1 200 OK\r\nNoColon\r\n\r\n",
        b"HTTP/1.1 200 OK\r\n\r\n",
        b"HTTP/1.1 200 OK\r\nX: 1\r\n\r\n",
    ]:
        if raw == b"HTTP/1.1 200 OK\r\n\r\n":
            res, _ = parse_http_response(raw)
            require(res == "Ok", "empty headers valid")
        elif raw == b"HTTP/1.1 200 OK\r\nX: 1\r\n\r\n":
            res, _ = parse_http_response(raw)
            require(res == "Ok", "single header valid")
        else:
            res, err = parse_http_response(raw)
            require(res == "Err", f"malformed response accepted: {raw!r} -> {err}")
    for start, expected in [
        (b"HTTP/1.1 200 OK\r\n\r\n", 200),
        (b"HTTP/1.0 204 No Content\r\n\r\n", 204),
        (b"HTTP/0.9 304 Not Modified\r\n\r\n", 304),
        (b"HTTP/2.0 599 Custom\r\n\r\n", 599),
        (b"HTTP/1.1 100 Continue\r\n\r\n", 100),
        (b"HTTP/1.1 101 Switching Protocols\r\n\r\n", 101),
        (b"HTTP/1.1  200  OK \r\n\r\n", 200),
        (b"HTTP/1.1 200\r\n\r\n", 200),
    ]:
        res, resp = parse_http_response(start)
        require(res == "Ok", f"valid status line rejected: {start!r}: {resp}")
        eq(resp["status_code"], expected, f"status {start!r}")
    for bad in [
        b"",
        b"HTTP/1.1 200 OK",
        b"\r\n\r\n",
        b"HTTP/1.1 099 Low\r\n\r\n",
        b"HTTP/1.1 600 High\r\n\r\n",
        b"HTTP/1.1 abc Bad\r\n\r\n",
        b"HTTP/1 200 OK\r\n\r\n",
        b"HTTP/11 200 OK\r\n\r\n",
        b"http/1.1 200 OK\r\n\r\n",
        b"HTTP/1.1 200 O\x01K\r\n\r\n",
        b"HTTP/1.1\t200 OK\r\n\r\n",
    ]:
        res, err = parse_http_response(bad)
        require(res == "Err", f"malformed response accepted: {bad!r} -> {err}")
    # 1xx interim skipping
    raw = b"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\n\r\nfinal"
    res, resp = parse_http_response(raw)
    require(res == "Ok" and resp["status_code"] == 200 and resp["body"] == b"final", "100 skip")
    raw = b"HTTP/1.1 103 Early Hints\r\n\r\nHTTP/1.1 103 Early Hints\r\n\r\nHTTP/1.1 200 OK\r\n\r\nfinal"
    res, resp = parse_http_response(raw)
    require(res == "Ok" and resp["status_code"] == 200, "103 chain skip")
    res, resp = parse_http_response(b"HTTP/1.1 101 Switching Protocols\r\n\r\nHTTP/1.1 200 OK\r\n\r\n")
    require(res == "Ok" and resp["status_code"] == 101, "101 not skipped")
    res, resp = parse_http_response(b"HTTP/1.1 100 Continue\r\n\r\nbody")
    require(res == "Ok" and resp["status_code"] == 100 and resp["body"] == b"body", "1xx body not HTTP")
    res, err = parse_http_response(b"HTTP/1.1 100 Continue\r\n\r\nHTTP/not-a-response")
    require(res == "Err", "malformed next response after 1xx")
    # 8 skip bound: 9 interim responses then 200 returns the 9th interim
    chain = b""
    for _ in range(9):
        chain += b"HTTP/1.1 100 Continue\r\n\r\n"
    chain += b"HTTP/1.1 200 OK\r\n\r\nfinal"
    res, resp = parse_http_response(chain)
    require(res == "Ok" and resp["status_code"] == 100, "1xx skip bound behavior")


def check_request() -> None:
    raw = b"GET / HTTP/1.1\r\nHost: x\r\n\r\n"
    res, req = parse_http_request(raw)
    require(res == "Ok" and req["method_name"] == "GET" and req["target"] == "/" and req["version"] == "HTTP/1.1", "simple request")
    raw = b"POST /a?b=c HTTP/1.0\r\nContent-Length: 5\r\n\r\nhello"
    res, req = parse_http_request(raw)
    require(res == "Ok" and req["body"] == b"hello", "request body")
    raw = b"GET /a\tb HTTP/1.1\r\nHost: x\r\n\r\n"
    res, req = parse_http_request(raw)
    require(res == "Ok" and req["target"] == "/a\tb", "HTAB target accepted (counterexample)")
    raw = b"GET /a\x80b HTTP/1.1\r\nHost: x\r\n\r\n"
    res, req = parse_http_request(raw)
    require(res == "Ok" and req["target"] == "/a\ufffdb", "obs-text target decoded lossy")
    for bad in [
        b"",
        b"GET / HTTP/1.1",
        b"\r\n\r\n",
        b"GET /a b HTTP/1.1\r\n\r\n",
        b"GET /a\x01b HTTP/1.1\r\n\r\n",
        b"GET /a\x7fb HTTP/1.1\r\n\r\n",
        b"GET  HTTP/1.1\r\n\r\n",
        b"GET / HTTP/1\r\n\r\n",
        b"GET / http/1.1\r\n\r\n",
        b"GET / HTTP/1.1\r\nHost : x\r\n\r\n",
        b"GET / HTTP/1.1\r\nX: a\x01b\r\n\r\n",
        b" GET / HTTP/1.1\r\n\r\n",
        b"GET\t/ HTTP/1.1\r\n\r\n",
    ]:
        res, err = parse_http_request(bad)
        require(res == "Err", f"malformed request accepted: {bad!r} -> {err}")


def check_transfer_encoding_and_chunked() -> None:
    cases = [
        ([], ("Ok", "NoTe")),
        ([("Transfer-Encoding", "chunked")], ("Ok", "ChunkedTe")),
        ([("Transfer-Encoding", "gzip")], ("Ok", "NonChunkedTe")),
        ([("Transfer-Encoding", "gzip, chunked")], ("Ok", "ChunkedTe")),
        ([("Transfer-Encoding", "chunked, gzip")], ("Ok", "NonChunkedTe")),
        ([("Transfer-Encoding", "chunked, chunked")], ("Err", None)),
        ([("Transfer-Encoding", "chunked,")], ("Err", None)),
        ([("Transfer-Encoding", ",chunked")], ("Err", None)),
        ([("Transfer-Encoding", "")], ("Err", None)),
        ([("Transfer-Encoding", "CHUNKED")], ("Ok", "ChunkedTe")),
        ([("Transfer-Encoding", " chunked ")], ("Ok", "ChunkedTe")),
        ([("Transfer-Encoding", "chunked;foo")], ("Ok", "NonChunkedTe")),
        ([("Transfer-Encoding", "gzip"), ("Transfer-Encoding", "chunked")], ("Ok", "ChunkedTe")),
        ([("Transfer-Encoding", "chunked"), ("Transfer-Encoding", "gzip")], ("Ok", "NonChunkedTe")),
        ([("Transfer-Encoding", "chunked"), ("Transfer-Encoding", "chunked")], ("Err", None)),
        ([("transfer-encoding", "gzip, chunked")], ("Ok", "ChunkedTe")),
    ]
    for headers, expected in cases:
        res, kind = parse_transfer_encoding(headers)
        eq((res, kind if res == "Ok" else None), expected, f"TE {headers}")
    require(headers_have_chunked([("Transfer-Encoding", "gzip, chunked")]), "chunked true")
    require(not headers_have_chunked([("Transfer-Encoding", "chunked, gzip")]), "chunked false")
    require(not headers_have_chunked([("Transfer-Encoding", "chunked, chunked")]), "chunked err false")
    for text, expected in [
        ("0", 0),
        ("5", 5),
        ("A", 10),
        ("a", 10),
        ("0005", 5),
        ("7fffffff", 0x7FFFFFFF),
        ("7FFFFFFF", 0x7FFFFFFF),
        ("80000000", None),
        ("ffffffff", None),
        ("100000000", None),
        ("", None),
        (" 5", None),
        ("5 ", None),
        ("+5", None),
        ("-1", None),
        ("0x10", None),
        ("5;ext", 5),
        ("5;ext=val", 5),
        ("5;", 5),
        ("5;;", 5),
        ("5;ext\t", 5),
        ("5;ext\x01", None),
        ("5;ext\x7f", None),
        ("5;ext\r", None),
        ("5;ext\n", None),
    ]:
        res, val = parse_hex_size(text)
        if expected is None:
            require(res == "Err", f"bad chunk size accepted: {text!r} -> {val}")
        else:
            eq((res, val), ("Ok", expected), f"chunk size {text!r}")
    valid_chunked = [
        (b"0\r\n\r\n", b""),
        (b"5\r\nhello\r\n0\r\n\r\n", b"hello"),
        (b"5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n", b"hello world"),
        (b"A\r\n0123456789\r\n0\r\n\r\n", b"0123456789"),
        (b"0005\r\nhello\r\n0\r\n\r\n", b"hello"),
        (b"5;ext\r\nhello\r\n0\r\n\r\n", b"hello"),
        (b"5;ext=val\r\nhello\r\n0\r\n\r\n", b"hello"),
        (b"0;ext\r\n\r\n", b""),
        (b"0\r\nX-Trailer: y\r\n\r\n", b""),
        (b"0\r\nX-A: 1\r\nX-B: 2\r\n\r\n", b""),
        (b"0\r\nX-Tab: a\tb\r\n\r\n", b""),
        (b"0\r\nX-Obs: \xc3\xa9\r\n\r\n", b""),
        (b"0\r\nX-Empty:\r\n\r\n", b""),
        (b"0\r\nX-Colon: a:b\r\n\r\n", b""),
        (b"6\r\nhe\x00llo\r\n0\r\n\r\n", b"he\x00llo"),
    ]
    for raw, expected in valid_chunked:
        res, out = decode_chunked(raw)
        eq((res, out), ("Ok", expected), f"decode_chunked({raw!r})")
    invalid_chunked = [
        b"",
        b"0\r\n",
        b"0\r\n\r",
        b"0\r\n\rX",
        b"0\r\n\n",
        b"0\r\nX: y\r\n",
        b"0\r\nX: y\r\n\r\nEXTRA",
        b"0\r\n:empty\r\n\r\n",
        b"0\r\nX : y\r\n\r\n",
        b"0\r\nX: y\x01\r\n\r\n",
        b"0\r\nX: y\x7f\r\n\r\n",
        b"0\r\nX: y\r\n\n\r\n",
        b"0\r\nX: y\r\n\r\n\r\n",
        b"5\r\nhello\r\n0\r\n\r\nEXTRA",
        b"5\r\nhello\r\n",
        b"5\r\nhello",
        b"5\r\nhello\n",
        b"5\r\nhello\rX",
        b"5\r\nhello\r\n0\r\n",
        b"5\r\nhello\r\n0\r\nX: y\r\n",
        b"5\r\nhello\r\n0\r\nX: y\r\n\r\nEXTRA",
        b"5\r\nhello\r\n0\r\nX: y\r\n\r\n",
        b"5\r\nhello\r\n0\r\nX: y\r\n\r\n",
        b"80000000\r\n",
        b"ffffffff\r\n",
        b"5\r\nhello\r\n0\r\nX: y\r\n\r\n",
    ]
    # Remove the two intentionally valid entries from invalid list.
    invalid_chunked = [x for x in invalid_chunked if x not in (b"5\r\nhello\r\n0\r\nX: y\r\n\r\n",)]
    for raw in invalid_chunked:
        res, err = decode_chunked(raw)
        require(res == "Err", f"malformed chunked accepted: {raw!r} -> {err}")
    r = rng(0xC4A)
    for _ in range(200):
        chunks = [bytes(r.randrange(256) for _ in range(r.randint(1, 32))) for _ in range(r.randint(0, 5))]
        trailers = [(f"X-T{i}", f"v{i}") for i in range(r.randint(0, 3))]
        wire = encode_chunked(chunks, trailers)
        res, out = decode_chunked(wire)
        eq((res, out), ("Ok", b"".join(chunks)), f"chunked roundtrip {chunks!r}")


def check_content_length_and_entity_body() -> None:
    cases = [
        ([], ("Ok", None)),
        ([("Content-Length", "5")], ("Ok", 5)),
        ([("content-length", " 05 ")], ("Ok", 5)),
        ([("Content-Length", "5"), ("content-length", "5")], ("Ok", 5)),
        ([("Content-Length", "5"), ("content-length", "6")], ("Err", None)),
        ([("Content-Length", "5, 5")], ("Ok", 5)),
        ([("Content-Length", "5, 6")], ("Err", None)),
        ([("Content-Length", "5,")], ("Err", None)),
        ([("Content-Length", ",5")], ("Err", None)),
        ([("Content-Length", "")], ("Err", None)),
        ([("Content-Length", "+5")], ("Err", None)),
        ([("Content-Length", "-1")], ("Err", None)),
        ([("Content-Length", "5 5")], ("Err", None)),
        ([("Content-Length", str(I64_MAX))], ("Ok", I64_MAX)),
        ([("Content-Length", str(I64_MAX + 1))], ("Err", None)),
    ]
    for headers, expected in cases:
        res, cl = parse_http_content_length(headers)
        eq((res, cl if res == "Ok" else None), expected, f"CL {headers}")
    def resp(status=200, headers=None, body=b""):
        return {"status_code": status, "headers": headers or [], "body": body}
    for status in (100, 101, 199, 204, 304):
        res, out = extract_entity_body(resp(status, [("Transfer-Encoding", "chunked, chunked"), ("Content-Length", "bad")], b"body"))
        eq((res, out), ("Ok", b""), f"bodiless {status}")
    eq(extract_entity_body(resp(200, [], b"hello")), ("Ok", b"hello"), "no CL")
    eq(extract_entity_body(resp(200, [("Content-Length", "5")], b"helloEXTRA")), ("Ok", b"hello"), "CL truncate")
    eq(extract_entity_body(resp(200, [("Content-Length", "10")], b"hello")), ("Ok", b"hello"), "CL short preserve")
    eq(extract_entity_body(resp(200, [("Content-Length", "0")], b"hello")), ("Ok", b""), "CL zero")
    require(extract_entity_body(resp(200, [("Content-Length", "5"), ("Content-Length", "6")], b"hello"))[0] == "Err", "CL conflict")
    require(extract_entity_body(resp(200, [("Content-Length", "bad")], b"hello"))[0] == "Err", "CL malformed")
    eq(extract_entity_body(resp(200, [("Transfer-Encoding", "chunked"), ("Content-Length", "2")], b"5\r\nhello\r\n0\r\n\r\n")), ("Ok", b"hello"), "chunked precedence")
    eq(extract_entity_body(resp(200, [("Transfer-Encoding", "gzip"), ("Content-Length", "2")], b"helloEXTRA")), ("Ok", b"helloEXTRA"), "non-chunked TE ignores CL")
    eq(extract_entity_body(resp(200, [("Transfer-Encoding", "gzip, chunked")], b"5\r\nhello\r\n0\r\n\r\n")), ("Ok", b"hello"), "gzip,chunked")
    eq(extract_entity_body(resp(200, [("Transfer-Encoding", "chunked, gzip")], b"5\r\nhello\r\n0\r\n\r\n")), ("Ok", b"5\r\nhello\r\n0\r\n\r\n"), "chunked,gzip raw")
    require(extract_entity_body(resp(200, [("Transfer-Encoding", "chunked, chunked")], b"0\r\n\r\n"))[0] == "Err", "duplicate chunked")
    require(extract_entity_body(resp(200, [("Transfer-Encoding", "chunked")], b""))[0] == "Err", "empty chunked")
    require(extract_entity_body(resp(200, [("Transfer-Encoding", "chunked")], b"0\r\n\r\nEXTRA"))[0] == "Err", "chunked trailing")
    def req(headers=None, body=b""):
        return {"headers": headers or [], "body": body}
    eq(extract_request_entity_body(req([("Transfer-Encoding", "chunked")], b"5\r\nhello\r\n0\r\n\r\n")), ("Ok", b"hello"), "request chunked")
    require(extract_request_entity_body(req([("Transfer-Encoding", "gzip")], b"hello"))[0] == "Err", "request non-chunked TE")
    require(extract_request_entity_body(req([("Transfer-Encoding", "chunked, chunked")], b"0\r\n\r\n"))[0] == "Err", "request duplicate chunked")
    eq(extract_request_entity_body(req([("Content-Length", "5")], b"helloEXTRA")), ("Ok", b"hello"), "request CL truncate")
    eq(extract_request_entity_body(req([("Content-Length", "10")], b"hello")), ("Ok", b"hello"), "request CL short")
    eq(extract_request_entity_body(req([], b"hello")), ("Ok", b"hello"), "request no CL")
    require(extract_request_entity_body(req([("Content-Length", "5"), ("Content-Length", "6")], b"hello"))[0] == "Err", "request CL conflict")


def check_counterexamples(h: Harness) -> None:
    raw = b"GET /a\tb HTTP/1.1\r\nHost: x\r\n\r\n"
    res, req = parse_http_request(raw)
    require(res == "Ok", "model should reproduce accepted HTAB target")
    eq(req["target"], "/a\tb", "HTAB target")
    h.counterexample(
        "http-request-target-htab-accepted",
        input_desc="GET /a\\tb HTTP/1.1\\r\\nHost: x\\r\\n\\r\\n",
        actual=f"Ok, target={req['target']!r}",
        expected="Err(InvalidStartLine); RFC 9112 request-target grammar does not allow HTAB",
        invariant="request-target must reject HTAB/CTL; is_valid_http_field_value allows HTAB because it is also used for header values",
        severity="medium-low",
        source="http_payload/http_payload.mbt parse_http_request / is_valid_http_field_value",
        evidence="TAB_TARGET_OK target=/a\\tb",
    )


def main() -> None:
    h = Harness("http_payload invariants")
    h.check("header split + response status/header/1xx matrix", check_header_split_and_response)
    h.check("request line/header matrix", check_request)
    h.check("Transfer-Encoding + chunk-size + chunked decode/roundtrip", check_transfer_encoding_and_chunked)
    h.check("Content-Length + entity/request body extraction", check_content_length_and_entity_body)
    h.check("HTTP request-target HTAB counterexample", lambda: check_counterexamples(h))
    main_exit(h)


if __name__ == "__main__":
    main()
