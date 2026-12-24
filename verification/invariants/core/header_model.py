"""Models for header/header.mbt and header/date.mbt implicit invariants."""

from __future__ import annotations

import calendar
import sys

from checklib import Harness, eq, main_exit, require, rng, z3_prove_unsat

I32_MAX = 2147483647
I64_MAX = 9223372036854775807
VERSIONS = {"WARC/0.17", "WARC/1.0", "WARC/1.1"}
TOKEN_CHARS = set(
    "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    "!#$%&'*+-.^_`|~"
)


def is_leap_year(year: int) -> bool:
    return (year % 4 == 0 and year % 100 != 0) or year % 400 == 0


def days_in_month(year: int, month: int) -> int:
    if month in (1, 3, 5, 7, 8, 10, 12):
        return 31
    if month in (4, 6, 9, 11):
        return 30
    if month == 2:
        return 29 if is_leap_year(year) else 28
    return 0


def pad2(v: int) -> str:
    return f"{v:02d}"


def pad4(v: int) -> str:
    return f"{v:04d}"


def parse_fixed_digits(s: str, start: int, length: int) -> int | None:
    if start + length > len(s):
        return None
    acc = 0
    for ch in s[start : start + length]:
        if not ("0" <= ch <= "9"):
            return None
        acc = acc * 10 + (ord(ch) - 48)
    return acc


def build_validated_warc_date(
    year: int,
    month: int,
    day: int,
    hour: int,
    minute: int,
    second: int,
    fraction: str | None,
    raw: str,
) -> dict | None:
    if year < 1 or month < 1 or month > 12:
        return None
    if day < 1 or day > days_in_month(year, month):
        return None
    if hour < 0 or hour > 23 or minute < 0 or minute > 59 or second < 0 or second > 59:
        return None
    return {
        "year": year,
        "month": month,
        "day": day,
        "hour": hour,
        "minute": minute,
        "second": second,
        "fraction": fraction,
        "raw": raw,
    }


def parse_warc_date(raw_view: str) -> dict | None:
    raw = raw_view.strip()
    n = len(raw)
    if n < 20:
        return None
    if (
        raw[4] != "-"
        or raw[7] != "-"
        or raw[10] != "T"
        or raw[13] != ":"
        or raw[16] != ":"
        or raw[n - 1] != "Z"
    ):
        return None
    year = parse_fixed_digits(raw, 0, 4)
    month = parse_fixed_digits(raw, 5, 2)
    day = parse_fixed_digits(raw, 8, 2)
    hour = parse_fixed_digits(raw, 11, 2)
    minute = parse_fixed_digits(raw, 14, 2)
    second = parse_fixed_digits(raw, 17, 2)
    if None in (year, month, day, hour, minute, second):
        return None
    if n == 20:
        fraction = None
    else:
        frac_len = n - 1 - 20
        if raw[19] != "." or frac_len < 1 or frac_len > 9:
            return None
        for ch in raw[20 : n - 1]:
            if not ("0" <= ch <= "9"):
                return None
        fraction = raw[20 : n - 1]
    return build_validated_warc_date(
        year, month, day, hour, minute, second, fraction, raw
    )


def to_iso_string(d: dict) -> str:
    base = (
        pad4(d["year"])
        + "-"
        + pad2(d["month"])
        + "-"
        + pad2(d["day"])
        + "T"
        + pad2(d["hour"])
        + ":"
        + pad2(d["minute"])
        + ":"
        + pad2(d["second"])
    )
    if d["fraction"] is not None:
        return base + "." + d["fraction"] + "Z"
    return base + "Z"


def parse_cdxj_timestamp(raw_view: str) -> dict | None:
    raw = raw_view.strip()
    if len(raw) != 14:
        return None
    year = parse_fixed_digits(raw, 0, 4)
    month = parse_fixed_digits(raw, 4, 2)
    day = parse_fixed_digits(raw, 6, 2)
    hour = parse_fixed_digits(raw, 8, 2)
    minute = parse_fixed_digits(raw, 10, 2)
    second = parse_fixed_digits(raw, 12, 2)
    if None in (year, month, day, hour, minute, second):
        return None
    return build_validated_warc_date(
        year, month, day, hour, minute, second, None, raw
    )


def to_cdxj_timestamp(d: dict) -> str:
    return (
        pad4(d["year"])
        + pad2(d["month"])
        + pad2(d["day"])
        + pad2(d["hour"])
        + pad2(d["minute"])
        + pad2(d["second"])
    )


def parse_nonneg_int32(raw: str) -> int | None:
    s = raw.strip()
    if not s:
        return None
    acc = 0
    for ch in s:
        if not ("0" <= ch <= "9"):
            return None
        digit = ord(ch) - 48
        if acc > 214748364 or (acc == 214748364 and digit > 7):
            return None
        acc = acc * 10 + digit
    return acc


def parse_nonneg_int64(raw: str) -> int | None:
    s = raw.strip()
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


def is_warc_token_char(ch: str) -> bool:
    return ch in TOKEN_CHARS


def is_valid_header_name(name: str) -> bool:
    return bool(name) and all(is_warc_token_char(ch) for ch in name)


def sanitize_header_name(name: str) -> str:
    return "".join(ch for ch in name if is_warc_token_char(ch))


def sanitize_header_value(value: str) -> str:
    return "".join(" " if ch in "\r\n\x00" else ch for ch in value)


def parse_header(raw: bytes) -> tuple[str, list[tuple[str, str]]] | str:
    text = raw.decode("utf-8", errors="replace")
    parts = text.split("\n")
    raw_lines: list[str] = []
    num_parts = len(parts)
    for idx, part in enumerate(parts):
        if idx + 1 < num_parts:
            if part.endswith("\r"):
                line = part[:-1]
            else:
                return "InvalidHeaderLine: bare LF without preceding CR in WARC header"
        else:
            line = part
        if "\r" in line:
            return "InvalidHeaderLine: bare CR inside WARC header line"
        if "\x00" in line:
            return "InvalidHeaderLine: NUL byte inside WARC header line"
        raw_lines.append(line)
    if not raw_lines or raw_lines[0] == "":
        return "InvalidVersion: empty WARC header"
    version = raw_lines[0]
    if version not in VERSIONS:
        return f"InvalidVersion({version})"
    fields: list[tuple[str, str]] = []
    for line in raw_lines[1:]:
        if line == "":
            return "InvalidHeaderLine: empty line inside WARC header block"
        first = ord(line[0])
        if first == 32 or first == 9:
            if not fields:
                return f"InvalidHeaderLine({line})"
            k, v = fields[-1]
            cont = line.strip()
            if v == "":
                merged = cont
            elif cont == "":
                merged = v
            else:
                merged = v + " " + cont
            fields[-1] = (k, merged)
        else:
            if ":" not in line:
                return f"InvalidHeaderLine({line})"
            k, v = line.split(":", 1)
            if not is_valid_header_name(k):
                return f"InvalidHeaderLine({line})"
            fields.append((k, v.strip()))
    return version, fields


def serialize_header(version: str, fields: list[tuple[str, str]]) -> bytes:
    lines = [version]
    for k, v in fields:
        clean = sanitize_header_name(k)
        if not clean:
            continue
        lines.append(f"{clean}: {sanitize_header_value(v)}")
    return ("\r\n".join(lines) + "\r\n\r\n").encode("utf-8")


def get_all(fields: list[tuple[str, str]], name: str) -> list[str]:
    out = []
    for k, v in fields:
        clean = sanitize_header_name(k)
        if clean and clean.lower() == name.lower():
            out.append(v)
    return out


def get(fields: list[tuple[str, str]], name: str) -> str | None:
    vals = get_all(fields, name)
    return vals[0] if vals else None


def parse_content_length(fields: list[tuple[str, str]]) -> tuple[str, int | None]:
    all_vals = get_all(fields, "Content-Length")
    if not all_vals:
        return "MissingRequiredHeader", None
    if len(all_vals) > 1:
        return "InvalidContentLength: duplicate", None
    n = parse_nonneg_int64(all_vals[0])
    if n is None:
        return "InvalidContentLength", None
    return "Ok", n


def check_calendar_and_dates() -> None:
    for year in range(1, 10000):
        for month in range(1, 13):
            eq(
                days_in_month(year, month),
                calendar.monthrange(year, month)[1],
                f"days_in_month({year},{month})",
            )
    boundary_years = [1, 4, 100, 400, 1900, 2000, 2100, 9999]
    for year in boundary_years:
        for month in range(1, 13):
            last = days_in_month(year, month)
            for day in sorted({1, last, min(last + 1, 31)}):
                for hour, minute, second in [(0, 0, 0), (12, 34, 56), (23, 59, 59)]:
                    for frac in [None, "1", "123456789"]:
                        base = (
                            f"{year:04d}-{month:02d}-{day:02d}T"
                            f"{hour:02d}:{minute:02d}:{second:02d}"
                        )
                        text = base + ("" if frac is None else "." + frac) + "Z"
                        parsed = parse_warc_date(text)
                        if day > last:
                            require(parsed is None, f"invalid date accepted: {text}")
                            continue
                        require(parsed is not None, f"valid date rejected: {text}")
                        eq(to_iso_string(parsed), text, "iso roundtrip")
                        cdxj = f"{year:04d}{month:02d}{day:02d}{hour:02d}{minute:02d}{second:02d}"
                        eq(to_cdxj_timestamp(parsed), cdxj, "cdxj format")
                        parsed_cdxj = parse_cdxj_timestamp(cdxj)
                        require(parsed_cdxj is not None, f"cdxj rejected: {cdxj}")
                        eq(to_cdxj_timestamp(parsed_cdxj), cdxj, "cdxj roundtrip")
    invalid = [
        "0000-01-01T00:00:00Z",
        "2026-00-01T00:00:00Z",
        "2026-13-01T00:00:00Z",
        "2026-01-00T00:00:00Z",
        "2026-01-32T00:00:00Z",
        "2026-02-29T00:00:00Z",
        "2024-02-30T00:00:00Z",
        "2026-04-31T00:00:00Z",
        "2026-01-01T24:00:00Z",
        "2026-01-01T00:60:00Z",
        "2026-01-01T00:00:60Z",
        "2026-01-01T00:00:00.Z",
        "2026-01-01T00:00:00.1234567890Z",
        "2026-01-01T00:00:00.12aZ",
        "2026-01-01t00:00:00Z",
        "2026-01-01T00:00:00z",
        "2026-01-01 00:00:00Z",
        "2026-01-01T00:00:00Zx",
        "2026-01-01T00:00:00",
        "2026-1-01T00:00:00Z",
    ]
    for text in invalid:
        require(parse_warc_date(text) is None, f"invalid date accepted: {text}")
    require(parse_warc_date("  2026-01-01T00:00:00Z  ") is not None, "trimmed date")
    for bad in ["2026010100000", "202601010000000", "2026010100000000", "20260101000000000"]:
        require(parse_cdxj_timestamp(bad) is None, f"cdxj length accepted: {bad}")
    for bad in ["2026010100000a", "20261301000000", "20260229000000"]:
        require(parse_cdxj_timestamp(bad) is None, f"invalid cdxj accepted: {bad}")


def check_nonneg_ints() -> None:
    for fn, maxv in [(parse_nonneg_int32, I32_MAX), (parse_nonneg_int64, I64_MAX)]:
        cases = [
            ("0", 0),
            ("1", 1),
            ("00", 0),
            ("0000000000000000000000000000000000000001", 1),
            (str(maxv), maxv),
            (str(maxv + 1), None),
            (str(maxv) + "0", None),
            ("  " + str(maxv) + "  ", maxv),
            ("", None),
            (" ", None),
            ("-1", None),
            ("+1", None),
            ("1a", None),
            ("a1", None),
            ("1_0", None),
            ("0x10", None),
            ("1.0", None),
            ("１２３", None),
        ]
        for text, expected in cases:
            eq(fn(text), expected, f"{fn.__name__}({text!r})")
        for length in range(1, 5):
            for value in range(10**length):
                text = str(value).zfill(length)
                eq(fn(text), value, f"exhaustive {fn.__name__}({text})")
        r = rng(0xC0DE)
        for _ in range(2000):
            length = r.randint(1, 25)
            text = "".join(str(r.randint(0, 9)) for _ in range(length))
            value = int(text)
            eq(fn(text), value if value <= maxv else None, f"random {fn.__name__}({text})")
    smt32 = """
(set-logic QF_LIA)
(declare-const acc Int)
(declare-const digit Int)
(assert (and (>= acc 0) (<= acc 2147483647) (>= digit 0) (<= digit 9)))
(assert (not (= (or (> acc 214748364) (and (= acc 214748364) (> digit 7)))
                (> (+ (* acc 10) digit) 2147483647))))
(check-sat)
"""
    smt64 = """
(set-logic QF_LIA)
(declare-const acc Int)
(declare-const digit Int)
(assert (and (>= acc 0) (<= acc 9223372036854775807) (>= digit 0) (<= digit 9)))
(assert (not (= (or (> acc 922337203685477580) (and (= acc 922337203685477580) (> digit 7)))
                (> (+ (* acc 10) digit) 9223372036854775807))))
(check-sat)
"""
    z3_prove_unsat(smt32)
    z3_prove_unsat(smt64)


def check_header_parse_serialize() -> None:
    fields = [
        ("WARC-Type", "resource"),
        ("WARC-Record-ID", "<urn:uuid:1234>"),
        ("WARC-Date", "2026-12-24T00:00:00Z"),
        ("Content-Type", "text/plain; charset=utf-8"),
        ("Content-Length", "5"),
        ("X-Empty", ""),
        ("X-Tab", "a\tb"),
        ("X-Obs", "caf\u00e9"),
    ]
    for version in sorted(VERSIONS):
        wire = serialize_header(version, fields)
        require(wire.endswith(b"\r\n\r\n"), "serialized header terminator")
        parsed = parse_header(wire[:-4])
        require(not isinstance(parsed, str), f"parse failed: {parsed}")
        eq(parsed[0], version, "version roundtrip")
        eq(parsed[1], fields, "fields roundtrip")
    folded = parse_header(
        b"WARC/1.1\r\nX-A: one\r\n two\r\n\tthree\r\nX-B: \r\n four\r\nX-C: x\r\n "
    )
    require(not isinstance(folded, str), f"folded parse failed: {folded}")
    eq(folded[1], [("X-A", "one two three"), ("X-B", "four"), ("X-C", "x")], "fold")
    for raw in [
        b"",
        b"WARC/1.1\nX: y",
        b"WARC/1.1\r\nX: a\rb",
        b"WARC/1.1\r\nX: a\x00b",
        b"WARC/1.1\r\n\r\nX: y",
        b"WARC/2.0\r\nX: y",
        b"WARC/1.1\r\nBad Name: x",
        b"WARC/1.1\r\nNoColon",
        b"WARC/1.1\r\n leading: x",
        b"WARC/1.1\r\nX : y",
    ]:
        require(isinstance(parse_header(raw), str), f"malformed header accepted: {raw!r}")
    parsed = parse_header(b"WARC/1.1\r\nX:  y  ")
    require(not isinstance(parsed, str), "trim parse")
    eq(parsed[1], [("X", "y")], "value trim")
    sanitized = serialize_header(
        "WARC/1.1",
        [("X-A", "a\r\nb\x00c"), ("Bad Name!", "v"), ("", "empty"), ("X-B", "ok")],
    )
    eq(
        sanitized,
        b"WARC/1.1\r\nX-A: a  b c\r\nBadName!: v\r\nX-B: ok\r\n\r\n",
        "serialize sanitization",
    )
    eq(parse_content_length([]), ("MissingRequiredHeader", None), "missing CL")
    eq(parse_content_length([("Content-Length", "5")]), ("Ok", 5), "valid CL")
    eq(parse_content_length([("content-length", " 05 ")]), ("Ok", 5), "trim/leading zero CL")
    eq(
        parse_content_length([("Content-Length", "5"), ("content-length", "5")])[0],
        "InvalidContentLength: duplicate",
        "duplicate CL",
    )
    eq(
        parse_content_length([("Content-Length", str(I64_MAX + 1))])[0],
        "InvalidContentLength",
        "overflow CL",
    )
    eq(
        parse_content_length([("Content-Length", "-1")])[0],
        "InvalidContentLength",
        "negative CL",
    )


def check_header_ctl_counterexample(h: Harness) -> None:
    raw = b"WARC/1.1\r\nX-Test: a\x01b\x7fc"
    parsed = parse_header(raw)
    require(not isinstance(parsed, str), "model should reproduce accepted CTL header")
    value = get(parsed[1], "X-Test")
    eq(value, "a\x01b\x7fc", "CTL value preserved")
    serialized = serialize_header("WARC/1.1", [("X-Test", value)])
    require(b"\x01" in serialized and b"\x7f" in serialized, "serialize preserves CTL")
    h.counterexample(
        "header-value-ctl-accepted",
        input_desc="WARC/1.1\\r\\nX-Test: a\\x01b\\x7fc",
        actual="Ok, X-Test = 'a\\x01b\\x7fc' (serialize also preserves both bytes)",
        expected="Err(InvalidHeaderLine) or sanitized value; CTL/DEL are not valid WARC field-value characters",
        invariant="WARC header field values must reject or sanitize CTL (0x00-0x1F) and DEL (0x7F), not only NUL/CR/LF",
        severity="low-medium",
        source="header/header.mbt WarcHeader::parse / sanitize_header_value",
        evidence="HDR_CTL_OK val=a\\u0001b\\x7fc",
    )


def main() -> None:
    h = Harness("header/date invariants")
    h.check("calendar + WarcDate/CDXJ parse/format roundtrip", check_calendar_and_dates)
    h.check("parse_nonneg_int32/64 boundaries + z3 overflow guard proof", check_nonneg_ints)
    h.check("WarcHeader parse/serialize/fold/Content-Length invariants", check_header_parse_serialize)
    h.check("header CTL counterexample", lambda: check_header_ctl_counterexample(h))
    main_exit(h)


if __name__ == "__main__":
    main()
