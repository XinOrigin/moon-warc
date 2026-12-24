"""Models for cdxj/cdxj.mbt implicit invariants."""

from __future__ import annotations

import calendar
import datetime as _dt
import json
import math

from checklib import Harness, eq, main_exit, require, rng, z3_prove_unsat
from surt_model import to_surt

I64_MAX = 9223372036854775807
I32_MAX = 2147483647
EPOCH_ORDINAL = _dt.date(1970, 1, 1).toordinal()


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


def parse_digits_slice(s: str, start: int, length: int) -> int | None:
    if start < 0 or length <= 0 or start + length > len(s):
        return None
    acc = 0
    for ch in s[start : start + length]:
        if not ("0" <= ch <= "9"):
            return None
        acc = acc * 10 + (ord(ch) - 48)
    return acc


def timestamp_to_epoch_seconds(ts: str) -> int | None:
    if len(ts) != 14:
        return None
    year = parse_digits_slice(ts, 0, 4)
    month = parse_digits_slice(ts, 4, 2)
    day = parse_digits_slice(ts, 6, 2)
    hour = parse_digits_slice(ts, 8, 2)
    minute = parse_digits_slice(ts, 10, 2)
    second = parse_digits_slice(ts, 12, 2)
    if None in (year, month, day, hour, minute, second):
        return None
    if year < 1 or month < 1 or month > 12:
        return None
    max_day = days_in_month(year, month)
    if day < 1 or day > max_day or hour > 23 or minute > 59 or second > 59:
        return None
    y = year - 1 if month <= 2 else year
    era = y // 400 if y >= 0 else (y - 399) // 400
    yoe = y - era * 400
    adj_m = month + (-3 if month > 2 else 9)
    doy = (153 * adj_m + 2) // 5 + day - 1
    doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
    days = era * 146097 + doe - 719468
    return days * 86400 + hour * 3600 + minute * 60 + second


def parse_cdxj_14(ts: str) -> bool:
    if len(ts) != 14:
        return False
    year = parse_digits_slice(ts, 0, 4)
    month = parse_digits_slice(ts, 4, 2)
    day = parse_digits_slice(ts, 6, 2)
    hour = parse_digits_slice(ts, 8, 2)
    minute = parse_digits_slice(ts, 10, 2)
    second = parse_digits_slice(ts, 12, 2)
    if None in (year, month, day, hour, minute, second):
        return False
    if year < 1 or month < 1 or month > 12:
        return False
    if day < 1 or day > days_in_month(year, month):
        return False
    return hour <= 23 and minute <= 59 and second <= 59


def is_valid_cdxj_timestamp(ts: str) -> bool:
    if len(ts) < 14 or len(ts) > 17:
        return False
    if any(not ("0" <= ch <= "9") for ch in ts):
        return False
    return parse_cdxj_14(ts[:14])


def parse_int64_string(s: str) -> int | None:
    clean = s.strip()
    if not clean:
        return None
    acc = 0
    for ch in clean:
        if not ("0" <= ch <= "9"):
            return None
        digit = ord(ch) - 48
        if acc > 922337203685477580 or (acc == 922337203685477580 and digit > 7):
            return None
        acc = acc * 10 + digit
    return acc


def parse_int64_json_val(v) -> int | None:
    if isinstance(v, str):
        return parse_int64_string(v)
    if isinstance(v, (int, float)) and not isinstance(v, bool):
        n = float(v)
        if math.isnan(n) or math.isinf(n) or n < 0.0 or math.floor(n) != n or n > 9007199254740991.0:
            return None
        return int(n)
    return None


def is_safe_cdxj_token(s: str) -> bool:
    if not s:
        return False
    return all(ord(ch) > 32 and ord(ch) != 127 for ch in s)


def parse_line(line_view: str):
    line = line_view.strip()
    if " " not in line:
        return ("Err", "InvalidLineFormat")
    surt_v, rest1 = line.split(" ", 1)
    rest1 = rest1.lstrip()
    if " " not in rest1:
        return ("Err", "InvalidLineFormat")
    ts_v, json_v = rest1.split(" ", 1)
    surt_key = surt_v
    timestamp = ts_v
    if not is_safe_cdxj_token(surt_key) or not timestamp or timestamp.startswith("{"):
        return ("Err", "InvalidLineFormat")
    json_raw = json_v.strip()
    try:
        parsed = json.loads(
            json_raw,
            parse_constant=lambda x: (_ for _ in ()).throw(ValueError(x)),
        )
    except Exception:
        return ("Err", "InvalidJsonBlock")
    if not isinstance(parsed, dict):
        return ("Err", "InvalidJsonBlock")
    url = parsed.get("url")
    if not isinstance(url, str):
        return ("Err", "MissingJsonField(url)")
    length = parse_int64_json_val(parsed.get("length")) if "length" in parsed else None
    if "length" not in parsed:
        return ("Err", "MissingJsonField(length)")
    if length is None:
        return ("Err", "InvalidJsonBlock(length)")
    offset = parse_int64_json_val(parsed.get("offset")) if "offset" in parsed else None
    if "offset" not in parsed:
        return ("Err", "MissingJsonField(offset)")
    if offset is None:
        return ("Err", "InvalidJsonBlock(offset)")
    if "status" not in parsed or parsed["status"] is None:
        status = None
    else:
        st = parse_int64_json_val(parsed["status"])
        if st is None:
            return ("Err", "InvalidJsonBlock(status)")
        if st > I32_MAX:
            return ("Err", "InvalidJsonBlock(status overflow)")
        status = st
    filename = parsed.get("filename") if isinstance(parsed.get("filename"), str) else ""
    mime = parsed.get("mime") if isinstance(parsed.get("mime"), str) else None
    if isinstance(parsed.get("warc-type"), str):
        warc_type = parsed["warc-type"]
    else:
        warc_type = "revisit" if mime is not None and mime.strip().lower() == "warc/revisit" else "response"
    digest = parsed.get("digest") if isinstance(parsed.get("digest"), str) else None
    if not is_valid_cdxj_timestamp(timestamp):
        return ("Err", "InvalidLineFormat")
    return (
        "Ok",
        {
            "surt": surt_key,
            "timestamp": timestamp,
            "url": url,
            "mime": mime,
            "status": status,
            "digest": digest,
            "length": length,
            "offset": offset,
            "filename": filename,
            "warc_type": warc_type,
        },
    )


def compare_entries(a: dict, b: dict) -> int:
    for key in ("surt", "timestamp"):
        if a[key] < b[key]:
            return -1
        if a[key] > b[key]:
            return 1
    if a["offset"] < b["offset"]:
        return -1
    if a["offset"] > b["offset"]:
        return 1
    for key in ("warc_type", "url"):
        if a[key] < b[key]:
            return -1
        if a[key] > b[key]:
            return 1
    da, db = a["digest"], b["digest"]
    if da is None and db is None:
        return 0
    if da is None:
        return -1
    if db is None:
        return 1
    if da < db:
        return -1
    if da > db:
        return 1
    return 0


def sort_key(e: dict):
    d = e["digest"]
    return (
        e["surt"],
        e["timestamp"],
        e["offset"],
        e["warc_type"],
        e["url"],
        (0, "") if d is None else (1, d),
    )


def lower_bound_surt(entries: list[dict], target: str) -> int:
    lo, hi = 0, len(entries)
    while lo < hi:
        mid = lo + (hi - lo) // 2
        if entries[mid]["surt"] < target:
            lo = mid + 1
        else:
            hi = mid
    return lo


def lookup_exact(entries: list[dict], url: str) -> list[dict]:
    res, key = to_surt(url)
    if res == "Err":
        return []
    out = []
    idx = lower_bound_surt(entries, key)
    while idx < len(entries) and entries[idx]["surt"] == key:
        out.append(entries[idx])
        idx += 1
    return out


def lookup_prefix(entries: list[dict], prefix: str) -> list[dict]:
    out = []
    idx = lower_bound_surt(entries, prefix)
    while idx < len(entries) and entries[idx]["surt"].startswith(prefix):
        out.append(entries[idx])
        idx += 1
    return out


def lookup_closest(entries: list[dict], url: str, target_timestamp: str):
    matches = lookup_exact(entries, url)
    if not matches:
        return None
    target_sec = timestamp_to_epoch_seconds(target_timestamp.strip())
    if target_sec is None:
        return matches[0]
    best = matches[0]
    best_diff = I64_MAX
    v = timestamp_to_epoch_seconds(best["timestamp"])
    if v is not None:
        best_diff = abs(v - target_sec)
    for cand in matches[1:]:
        v = timestamp_to_epoch_seconds(cand["timestamp"])
        diff = abs(v - target_sec) if v is not None else I64_MAX
        if diff < best_diff:
            best = cand
            best_diff = diff
    return best


def make_entry(surt="org,example)/x", timestamp="20261125120000", offset=0, warc_type="response", url="https://example.org/x", digest=None):
    return {
        "surt": surt,
        "timestamp": timestamp,
        "url": url,
        "mime": None,
        "status": None,
        "digest": digest,
        "length": 1,
        "offset": offset,
        "filename": "a.warc",
        "warc_type": warc_type,
    }


def check_timestamp_epoch() -> None:
    for year in range(2000, 2400):
        for month in range(1, 13):
            last = calendar.monthrange(year, month)[1]
            for day in range(1, last + 1):
                ts = f"{year:04d}{month:02d}{day:02d}000000"
                expected = (_dt.date(year, month, day).toordinal() - EPOCH_ORDINAL) * 86400
                eq(timestamp_to_epoch_seconds(ts), expected, f"epoch {ts}")
    for year in (1, 4, 100, 400, 1900, 2000, 2100, 9999):
        for month in (1, 2, 3, 12):
            last = calendar.monthrange(year, month)[1]
            for day in (1, last):
                ts = f"{year:04d}{month:02d}{day:02d}000000"
                expected = (_dt.date(year, month, day).toordinal() - EPOCH_ORDINAL) * 86400
                eq(timestamp_to_epoch_seconds(ts), expected, f"boundary epoch {ts}")
    base = _dt.date(2024, 2, 29).toordinal() - EPOCH_ORDINAL
    for hour in range(24):
        for minute in range(60):
            for second in range(60):
                ts = f"20240229{hour:02d}{minute:02d}{second:02d}"
                eq(
                    timestamp_to_epoch_seconds(ts),
                    base * 86400 + hour * 3600 + minute * 60 + second,
                    f"time {ts}",
                )
    for bad in [
        "2026010100000",
        "202601010000000",
        "2026010100000000",
        "20260101000000000",
        "2026010100000a",
        "20260001000000",
        "20261301000000",
        "20260100000000",
        "20260132000000",
        "20260229000000",
        "20260101240000",
        "20260101006000",
        "20260101000060",
        "00000101000000",
        " 20260101000000",
    ]:
        require(timestamp_to_epoch_seconds(bad) is None, f"invalid timestamp accepted: {bad}")


def check_timestamp_validation() -> None:
    for ts in ["20261125120000", "202611251200001", "2026112512000010", "20261125120000100"]:
        require(is_valid_cdxj_timestamp(ts), f"valid cdxj timestamp rejected: {ts}")
    for ts in [
        "2026112512000",
        "202611251200000000",
        "2026112512000a",
        "20261325120000",
        "20260229120000",
        "202611251200001a",
    ]:
        require(not is_valid_cdxj_timestamp(ts), f"invalid cdxj timestamp accepted: {ts}")
    for ts in ["202611251200001", "2026112512000010", "20261125120000100"]:
        require(timestamp_to_epoch_seconds(ts) is None, f"non-14 timestamp compared: {ts}")


def check_parse_line() -> None:
    base = '{"url":"https://example.org/x","length":"10","offset":"0"}'
    res, e = parse_line(f"org,example)/x 20261125120000 {base}")
    require(res == "Ok", f"valid line rejected: {e}")
    eq(e["surt"], "org,example)/x", "surt")
    eq(e["timestamp"], "20261125120000", "timestamp")
    eq(e["url"], "https://example.org/x", "url")
    eq(e["length"], 10, "length")
    eq(e["offset"], 0, "offset")
    eq(e["status"], None, "status default")
    eq(e["filename"], "", "filename default")
    eq(e["warc_type"], "response", "warc-type default")
    res, e = parse_line(
        'org,example)/x 20261125120000100 {"url":"u","length":10,"offset":0,"status":200,"filename":"f","mime":"text/html","digest":"md5:x","warc-type":"resource"}'
    )
    require(res == "Ok", f"number fields rejected: {e}")
    eq(e["length"], 10, "number length")
    eq(e["offset"], 0, "number offset")
    eq(e["status"], 200, "status")
    eq(e["filename"], "f", "filename")
    eq(e["mime"], "text/html", "mime")
    eq(e["digest"], "md5:x", "digest")
    eq(e["warc_type"], "resource", "warc-type")
    res, e = parse_line('org,example)/x 20261125120000 {"url":"u","length":"5","offset":"0","status":null,"mime":"WARC/REVISIT"}')
    require(res == "Ok", f"revisit default rejected: {e}")
    eq(e["status"], None, "status null")
    eq(e["warc_type"], "revisit", "revisit default")
    res, e = parse_line('org,example)/x 20261125120000 {"url":"u","length":" 5 ","offset":"0","status":"2147483647"}')
    require(res == "Ok", f"string trim/status max rejected: {e}")
    eq(e["length"], 5, "trim length")
    eq(e["status"], I32_MAX, "status max")
    res, e = parse_line('org,example)/x 20261125120000 {"url":"u","length":1e3,"offset":0}')
    require(res == "Ok" and e["length"] == 1000, "JSON number 1e3")
    bad_lines = [
        "",
        "onlyone",
        "org,example)/x 20261125120000",
        "org,example)/x 20261125120000 not-json",
        "org,example)/x 20261125120000 []",
        'org,example)/x 20261125120000 {"length":"1","offset":"0"}',
        'org,example)/x 20261125120000 {"url":"u","offset":"0"}',
        'org,example)/x 20261125120000 {"url":"u","length":"1"}',
        'org,example)/x 20261125120000 {"url":"u","length":"-1","offset":"0"}',
        'org,example)/x 20261125120000 {"url":"u","length":"9223372036854775808","offset":"0"}',
        'org,example)/x 20261125120000 {"url":"u","length":9007199254740992,"offset":0}',
        'org,example)/x 20261125120000 {"url":"u","length":1.5,"offset":0}',
        'org,example)/x 20261125120000 {"url":"u","length":-1,"offset":0}',
        'org,example)/x 20261125120000 {"url":"u","length":NaN,"offset":0}',
        'org,example)/x 20261125120000 {"url":"u","length":"1","offset":"0","status":2147483648}',
        'org,example)/x 20261125120000 {"url":"u","length":"1","offset":"0","status":-1}',
        'org,example)/x 20261325120000 {"url":"u","length":"1","offset":"0"}',
        'org,example)/x 2026112512000 {"url":"u","length":"1","offset":"0"}',
        'org,example)/x 2026112512000012345 {"url":"u","length":"1","offset":"0"}',
        'org,example)/x\t20261125120000 {"url":"u","length":"1","offset":"0"}',
    ]
    for line in bad_lines:
        res, err = parse_line(line)
        require(res == "Err", f"malformed line accepted: {line!r} -> {err}")
    # unsafe surt tokens
    for surt in ["a b", "a\x01b", "a\x7fb"]:
        line = f'{surt} 20261125120000 {{"url":"u","length":"1","offset":"0"}}'
        require(parse_line(line)[0] == "Err", f"unsafe surt accepted: {surt!r}")
    # parse_int64_string boundaries
    for text, expected in [
        ("0", 0),
        (str(I64_MAX), I64_MAX),
        (str(I64_MAX + 1), None),
        (" 5 ", 5),
        ("", None),
        ("-1", None),
        ("+1", None),
        ("1a", None),
    ]:
        eq(parse_int64_string(text), expected, f"parse_int64_string({text!r})")
    smt = """
(set-logic QF_LIA)
(declare-const acc Int)
(declare-const digit Int)
(assert (and (>= acc 0) (<= acc 9223372036854775807) (>= digit 0) (<= digit 9)))
(assert (not (= (or (> acc 922337203685477580) (and (= acc 922337203685477580) (> digit 7)))
                (> (+ (* acc 10) digit) 9223372036854775807))))
(check-sat)
"""
    z3_prove_unsat(smt)


def check_compare_and_lookup() -> None:
    r = rng(0xCD0)
    surts = ["com,a)/", "com,b)/", "org,example)/a", "org,example)/b", "org,example)/c"]
    timestamps = ["20260101000000", "20260101000001", "20260101000002", "20261125120000"]
    entries = []
    for i in range(80):
        entries.append(
            make_entry(
                surt=r.choice(surts),
                timestamp=r.choice(timestamps),
                offset=r.randint(0, 5),
                warc_type=r.choice(["response", "resource", "revisit"]),
                url=r.choice(["https://example.org/a", "https://example.org/b", "https://example.org/c"]),
                digest=r.choice([None, "md5:a", "md5:b", "sha1:c"]),
            )
        )
    # comparator axioms
    for a in entries[:20]:
        eq(compare_entries(a, a), 0, "reflexive")
        for b in entries[:20]:
            eq(compare_entries(a, b), -compare_entries(b, a), "antisymmetry")
            for c in entries[:10]:
                ab = compare_entries(a, b)
                bc = compare_entries(b, c)
                ac = compare_entries(a, c)
                if ab <= 0 and bc <= 0:
                    require(ac <= 0, "transitivity")
    sorted_entries = sorted(entries, key=sort_key)
    for i in range(len(sorted_entries) - 1):
        require(compare_entries(sorted_entries[i], sorted_entries[i + 1]) <= 0, "sort order")
    # lower_bound / exact / prefix vs brute force
    for target in surts + ["", "com,", "org,example)/", "zzz"]:
        idx = lower_bound_surt(sorted_entries, target)
        expected_idx = next((i for i, e in enumerate(sorted_entries) if e["surt"] >= target), len(sorted_entries))
        eq(idx, expected_idx, f"lower_bound({target})")
        got_prefix = lookup_prefix(sorted_entries, target)
        expected_prefix = [e for e in sorted_entries if e["surt"].startswith(target)]
        eq(got_prefix, expected_prefix, f"lookup_prefix({target})")
    for url in ["https://example.org/a", "https://example.org/b", "https://example.org/c", "http://a,b.com/", "not a uri"]:
        got = lookup_exact(sorted_entries, url)
        res, key = to_surt(url)
        expected = [e for e in sorted_entries if res == "Ok" and e["surt"] == key]
        eq(got, expected, f"lookup_exact({url})")
    # lookup_closest 14-digit vs brute force
    for _ in range(200):
        url = r.choice(["https://example.org/a", "https://example.org/b", "https://example.org/c"])
        target = r.choice(timestamps)
        got = lookup_closest(sorted_entries, url, target)
        matches = lookup_exact(sorted_entries, url)
        if not matches:
            require(got is None, "closest none")
            continue
        target_sec = timestamp_to_epoch_seconds(target)
        best = matches[0]
        best_diff = abs(timestamp_to_epoch_seconds(best["timestamp"]) - target_sec)
        for cand in matches[1:]:
            diff = abs(timestamp_to_epoch_seconds(cand["timestamp"]) - target_sec)
            if diff < best_diff:
                best, best_diff = cand, diff
        eq(got, best, f"closest({url},{target})")


def check_counterexamples(h: Harness) -> None:
    e1 = make_entry(timestamp="20261125120000100", offset=0)
    e2 = make_entry(timestamp="20261125120000900", offset=1)
    entries = sorted([e1, e2], key=sort_key)
    got = lookup_closest(entries, "https://example.org/x", "20261125120000800")
    eq(got["timestamp"], "20261125120000100", "17-digit entry closest actual")
    h.counterexample(
        "cdxj-lookup-closest-17-digit-entry",
        input_desc="entries 20261125120000100 and 20261125120000900; target 20261125120000800",
        actual=f"returns {got['timestamp']!r}",
        expected="returns '20261125120000900' (100ms away vs 700ms away)",
        invariant="lookup_closest must compare all timestamps accepted by is_valid_cdxj_timestamp/parse_line (14..17 digits)",
        severity="medium-high",
        source="cdxj/cdxj.mbt timestamp_to_epoch_seconds / is_valid_cdxj_timestamp / lookup_closest",
        evidence="CLOSEST_17=20261125120000100",
    )
    f1 = make_entry(timestamp="20261125120000", offset=0)
    f2 = make_entry(timestamp="20261125120010", offset=1)
    entries2 = sorted([f1, f2], key=sort_key)
    got2 = lookup_closest(entries2, "https://example.org/x", "20261125120009000")
    eq(got2["timestamp"], "20261125120000", "17-digit target closest actual")
    h.counterexample(
        "cdxj-lookup-closest-17-digit-target",
        input_desc="entries 20261125120000 and 20261125120010; target 20261125120009000",
        actual=f"returns {got2['timestamp']!r}",
        expected="returns '20261125120010' (1s away vs 9s away)",
        invariant="lookup_closest must parse 17-digit millisecond targets accepted by CDXJ timestamp grammar",
        severity="medium-high",
        source="cdxj/cdxj.mbt timestamp_to_epoch_seconds / lookup_closest",
        evidence="CLOSEST_TARGET17=20261125120000",
    )
    # 15/16-digit entries are also accepted by parse_line but not comparable
    g1 = make_entry(timestamp="202611251200001", offset=0)
    g2 = make_entry(timestamp="202611251200009", offset=1)
    entries3 = sorted([g1, g2], key=sort_key)
    got3 = lookup_closest(entries3, "https://example.org/x", "20261125120000")
    eq(got3["timestamp"], "202611251200001", "15-digit entry closest actual")
    h.counterexample(
        "cdxj-lookup-closest-15-16-digit-entry",
        input_desc="entries 202611251200001 and 202611251200009; target 20261125120000",
        actual=f"returns {got3['timestamp']!r}",
        expected="compare accepted 15/16-digit timestamps or reject them at parse_line",
        invariant="parse_line accepts 14..17 digit timestamps but lookup_closest only compares 14-digit timestamps",
        severity="medium",
        source="cdxj/cdxj.mbt is_valid_cdxj_timestamp / timestamp_to_epoch_seconds / lookup_closest",
        evidence="CLOSEST_ENTRY15=202611251200001; timestamp_to_epoch_seconds returns None for 15/16/17 digits",
    )


def main() -> None:
    h = Harness("cdxj invariants")
    h.check("timestamp_to_epoch_seconds vs datetime (400-year cycle + boundaries + all times)", check_timestamp_epoch)
    h.check("is_valid_cdxj_timestamp 14..17 digit matrix", check_timestamp_validation)
    h.check("parse_line JSON/field/timestamp matrix + parse_int64_string z3 guard", check_parse_line)
    h.check("compare_entries total order + lower_bound/lookup_exact/lookup_prefix/lookup_closest", check_compare_and_lookup)
    h.check("CDXJ lookup_closest counterexamples", lambda: check_counterexamples(h))
    main_exit(h)


if __name__ == "__main__":
    main()
