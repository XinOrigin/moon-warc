"""Executable model of pipeline/wacz.mbt and pipeline/wacz_remote.mbt.

Covers:
  W1  package_wacz / verify_wacz package roundtrip invariants
  W2  verify_wacz resource/index/range/slice limits and CLI load drift
  W3  verify_wacz vs WaczRemoteSession manifest/CDXJ validation drift
  W4  WaczRemoteSession accounting and state-machine invariants
  W5  remote replay acceptance invariants
  W6  remote_normalize_cdxj_digest ambiguity
"""

from __future__ import annotations

import copy
import hashlib
import itertools
from pathlib import Path

from checklib import Checker, run_model

ROOT = Path(__file__).resolve().parents[3]

VERIFY_MAX_INDEX_BYTES = 134217728
VERIFY_NON_ARCHIVE_EXTRACT_LIMIT = 67108864
CLI_EXTRACT_LIMIT = 67108864
REMOTE_DEFAULT_MAX_MANIFEST_BYTES = 16777216
REMOTE_DEFAULT_MAX_TOTAL_INDEX_BYTES = 67108864
REMOTE_DEFAULT_MAX_REPLAY_COMPRESSED = 33554432
I64_MAX = 9223372036854775807


# ---------------------------------------------------------------------------
# W1: package_wacz / verify_wacz package roundtrip
# ---------------------------------------------------------------------------

def sanitize_wacz_basename(raw: str, fallback: str) -> str:
    trimmed = raw.strip()
    last_sep = -1
    for i, ch in enumerate(trimmed):
        if ch in ("/", "\\"):
            last_sep = i
    base = trimmed[last_sep + 1:].strip() if last_sep >= 0 else trimmed
    if base in ("", ".", ".."):
        return fallback
    for ch in base:
        c = ord(ch)
        if c < 32 or c == 127 or 128 <= c <= 159:
            return fallback
    return base


def sanitize_wacz_filename(raw: str) -> str:
    return sanitize_wacz_basename(raw, "data.warc.gz")


def sanitize_wacz_index_name(raw: str) -> str:
    base = sanitize_wacz_basename(raw, "index.cdx")
    lower = base.lower()
    if lower.endswith(".cdx") or lower.endswith(".cdxj"):
        return base
    return "index.cdx"


def check_sanitizers(c: Checker) -> None:
    samples = [
        "", " ", ".", "..", "data.warc.gz", "dir/data.warc.gz", "dir\\data.warc.gz",
        "a/b/../c", "a//b", "foo.cdx", "foo.cdxj", "foo.CDX", "foo.cdx.gz",
        "index.cdx", "x\x01y", "x\x7fy", "x\x80y", "x\x9fy", "  spaced  ",
        "a/b/", "a/b/.", "a/b/..", "a/b/c.dx", "a/b/c.cdxj",
    ]
    for raw in samples:
        c.case()
        fn = sanitize_wacz_filename(raw)
        c.check(fn != "", "filename non-empty")
        c.check("/" not in fn and "\\" not in fn, "filename has no path separator")
        c.check(fn not in (".", ".."), "filename not dot segment")
        c.check(all(not (ord(ch) < 32 or ord(ch) == 127 or 128 <= ord(ch) <= 159) for ch in fn), "filename no control chars")
        idx = sanitize_wacz_index_name(raw)
        c.check(idx != "", "index name non-empty")
        c.check("/" not in idx and "\\" not in idx, "index name has no path separator")
        c.check(idx.lower().endswith(".cdx") or idx.lower().endswith(".cdxj"), "index name has cdx/cdxj suffix")
        c.check(all(not (ord(ch) < 32 or ord(ch) == 127 or 128 <= ord(ch) <= 159) for ch in idx), "index name no control chars")


def build_pages_entries(records: list[dict]) -> list[dict]:
    entries = []
    seen = set()
    for rec in records:
        if rec["wtype"] != "response":
            continue
        url = (rec.get("url") or "").strip()
        if not url:
            continue
        date = (rec.get("date") or "").strip()
        if not date or not rec.get("date_valid", False):
            continue
        if not rec.get("http_parse_ok", True):
            continue
        if rec.get("status") != 200:
            continue
        mime = (rec.get("mime") or "").lower()
        if not (mime == "text/html" or mime == "application/xhtml+xml"):
            continue
        ts = rec["iso_ts"]
        key = (url, ts)
        if key in seen:
            continue
        seen.add(key)
        title = rec.get("html_title") or url
        entries.append({"url": url, "ts": ts, "title": title})
    return entries


def build_cdxj_entries(records: list[dict]) -> list[dict]:
    entries = []
    for rec in records:
        if rec["wtype"] not in ("response", "resource", "revisit", "conversion"):
            continue
        url = rec.get("url")
        if not url:
            continue
        if not rec.get("date_valid", False):
            continue
        entries.append({
            "url": url,
            "timestamp": rec["cdxj_ts"],
            "warc_type": rec["wtype"],
            "offset": rec.get("offset", 0),
            "length": rec.get("length", 1),
        })
    return entries


def model_package_wacz(
    records: list[dict],
    warc_gz_len: int,
    warc_filename: str = "data.warc.gz",
    index_filename: str = "index.cdx",
    title: str = "moon-warc archive",
    main_page_url: str | None = None,
    main_page_date: str | None = None,
) -> dict:
    clean_warc = sanitize_wacz_filename(warc_filename)
    clean_index = sanitize_wacz_index_name(index_filename)
    warc_path = "archive/" + clean_warc
    index_path = "indexes/" + clean_index
    pages_path = "pages/pages.jsonl"
    pages_entries = build_pages_entries(records)
    pages_jsonl = (
        '{"format":"json-pages-1.0","id":"pages","title":"All Pages"}\n'
        + "".join(
            '{"url":"%s","ts":"%s","title":"%s"}\n' % (e["url"], e["ts"], e["title"])
            for e in pages_entries
        )
    )
    cdxj_entries = build_cdxj_entries(records)
    cdxj_text = "" if not cdxj_entries else "\n".join(
        "%s %s {}" % (e["url"], e["timestamp"]) for e in cdxj_entries
    ) + "\n"
    resources = [
        {"name": clean_warc, "path": warc_path, "bytes": warc_gz_len,
         "hash": "sha256:" + hashlib.sha256(b"warc").hexdigest()},
        {"name": clean_index, "path": index_path, "bytes": len(cdxj_text.encode()),
         "hash": "sha256:" + hashlib.sha256(cdxj_text.encode()).hexdigest()},
        {"name": "pages.jsonl", "path": pages_path, "bytes": len(pages_jsonl.encode()),
         "hash": "sha256:" + hashlib.sha256(pages_jsonl.encode()).hexdigest()},
    ]
    dp = {
        "profile": "data-package",
        "wacz_version": "1.1.1",
        "title": title,
        "resources": resources,
    }
    if main_page_url is not None:
        dp["mainPageUrl"] = main_page_url
    if main_page_date is not None:
        dp["mainPageDate"] = main_page_date
    dp_json = repr(dp)
    dd = {
        "path": "datapackage.json",
        "hash": "sha256:" + hashlib.sha256(dp_json.encode()).hexdigest(),
    }
    entries = [warc_path, index_path, pages_path, "datapackage.json", "datapackage-digest.json"]
    return {
        "entries": entries,
        "resources": resources,
        "datapackage": dp,
        "datapackage_json": dp_json,
        "datapackage_digest": dd,
        "datapackage_digest_json": repr(dd),
        "pages_jsonl": pages_jsonl,
        "pages_entries": pages_entries,
        "cdxj_text": cdxj_text,
        "cdxj_entries": cdxj_entries,
        "warc_path": warc_path,
        "index_path": index_path,
        "pages_path": pages_path,
    }


def model_verify_wacz_package(pkg: dict) -> tuple[str, object]:
    dp = pkg["datapackage"]
    if dp.get("profile") != "data-package":
        return ("Err", "profile")
    wv = dp.get("wacz_version")
    if not isinstance(wv, str) or not wv.strip():
        return ("Err", "wacz_version")
    title = dp.get("title")
    if title is not None and not isinstance(title, str):
        return ("Err", "title")
    for key in ("mainPageUrl", "mainPageDate"):
        if key in dp:
            val = dp[key]
            if not isinstance(val, str) or not val.strip():
                return ("Err", key)
    resources = dp.get("resources")
    if not isinstance(resources, list) or not resources:
        return ("Err", "resources")
    seen = set()
    archive_paths = []
    index_paths = []
    has_pages = False
    page_count = 0
    for res in resources:
        if not isinstance(res.get("name"), str) or not res["name"].strip():
            return ("Err", "resource_name")
        path = res.get("path")
        if not isinstance(path, str) or not path:
            return ("Err", "resource_path")
        if path in ("datapackage.json", "datapackage-digest.json"):
            return ("Err", "self_reference")
        if path in seen:
            return ("Err", "duplicate_path")
        seen.add(path)
        if path.startswith("archive/"):
            archive_paths.append(path)
        elif path.startswith("indexes/"):
            index_paths.append(path)
        elif path == "pages/pages.jsonl":
            has_pages = True
            lines = [ln.strip() for ln in pkg["pages_jsonl"].split("\n") if ln.strip()]
            if not lines:
                return ("Err", "pages_empty")
            for i, line in enumerate(lines):
                if i == 0:
                    if '"format":"json-pages-1.0"' not in line:
                        return ("Err", "pages_header")
                else:
                    if '"url"' not in line or '"ts"' not in line:
                        return ("Err", "pages_entry")
                    page_count += 1
    if not archive_paths:
        return ("Err", "no_archive")
    if not index_paths:
        return ("Err", "no_index")
    if not has_pages:
        return ("Err", "no_pages")
    cdxj_entries = pkg["cdxj_entries"]
    for e in cdxj_entries:
        if e["offset"] < 0 or e["length"] <= 0:
            return ("Err", "cdxj_range")
    return ("Ok", {
        "wacz_version": wv,
        "title": title,
        "entry_count": len(pkg["entries"]),
        "resource_count": len(resources),
        "archive_paths": archive_paths,
        "index_paths": index_paths,
        "page_count": page_count,
        "cdxj_entry_count": len(cdxj_entries),
        "range_verified_records": len(cdxj_entries),
    })


def check_package_roundtrip(c: Checker) -> None:
    record_specs = [
        {"wtype": "response", "url": "https://example.org/a", "date": "2026-12-07T10:00:00Z",
         "date_valid": True, "iso_ts": "2026-12-07T10:00:00Z", "cdxj_ts": "20261207100000",
         "status": 200, "mime": "text/html", "http_parse_ok": True, "html_title": "A"},
        {"wtype": "response", "url": "https://example.org/b", "date": "2026-12-07T10:00:01Z",
         "date_valid": True, "iso_ts": "2026-12-07T10:00:01Z", "cdxj_ts": "20261207100001",
         "status": 404, "mime": "text/html", "http_parse_ok": True, "html_title": "B"},
        {"wtype": "response", "url": "https://example.org/c", "date": "2026-12-07T10:00:02Z",
         "date_valid": True, "iso_ts": "2026-12-07T10:00:02Z", "cdxj_ts": "20261207100002",
         "status": 200, "mime": "text/plain", "http_parse_ok": True, "html_title": None},
        {"wtype": "response", "url": "https://example.org/a", "date": "2026-12-07T10:00:00Z",
         "date_valid": True, "iso_ts": "2026-12-07T10:00:00Z", "cdxj_ts": "20261207100000",
         "status": 200, "mime": "text/html", "http_parse_ok": True, "html_title": "A"},
        {"wtype": "resource", "url": "https://example.org/r", "date": "2026-12-07T10:00:03Z",
         "date_valid": True, "iso_ts": "2026-12-07T10:00:03Z", "cdxj_ts": "20261207100003",
         "status": None, "mime": "application/octet-stream", "http_parse_ok": True, "html_title": None},
        {"wtype": "revisit", "url": "https://example.org/a", "date": "2026-12-07T10:00:04Z",
         "date_valid": True, "iso_ts": "2026-12-07T10:00:04Z", "cdxj_ts": "20261207100004",
         "status": None, "mime": "warc/revisit", "http_parse_ok": True, "html_title": None},
        {"wtype": "request", "url": "https://example.org/a", "date": "2026-12-07T10:00:00Z",
         "date_valid": True, "iso_ts": "2026-12-07T10:00:00Z", "cdxj_ts": "20261207100000",
         "status": None, "mime": None, "http_parse_ok": True, "html_title": None},
        {"wtype": "warcinfo", "url": None, "date": "2026-12-07T10:00:00Z",
         "date_valid": True, "iso_ts": "2026-12-07T10:00:00Z", "cdxj_ts": "20261207100000",
         "status": None, "mime": None, "http_parse_ok": True, "html_title": None},
    ]
    for n in range(4):
        for combo in itertools.product(record_specs, repeat=n):
            c.case()
            pkg = model_package_wacz(list(combo), warc_gz_len=100 + n)
            c.eq(len(pkg["entries"]), 5, "5 ZIP entries")
            c.eq(len(set(pkg["entries"])), 5, "entries unique")
            c.eq(len(pkg["resources"]), 3, "3 datapackage resources")
            c.eq([r["path"] for r in pkg["resources"]],
                 [pkg["warc_path"], pkg["index_path"], pkg["pages_path"]],
                 "resource paths")
            for r in pkg["resources"]:
                c.check(r["path"] not in ("datapackage.json", "datapackage-digest.json"), "no self reference")
                c.check(r["bytes"] >= 0, "resource bytes non-negative")
                c.check(r["hash"].startswith("sha256:"), "resource sha256 hash")
            c.eq(pkg["datapackage"]["profile"], "data-package", "profile")
            c.eq(pkg["datapackage"]["wacz_version"], "1.1.1", "wacz_version")
            c.eq(pkg["datapackage"]["title"], "moon-warc archive", "default title")
            c.eq(pkg["datapackage_digest"]["path"], "datapackage.json", "digest path")
            c.check(pkg["datapackage_digest"]["hash"].startswith("sha256:"), "digest hash")
            lines = [ln for ln in pkg["pages_jsonl"].split("\n") if ln]
            c.check(len(lines) >= 1, "pages header present")
            c.check('"format":"json-pages-1.0"' in lines[0], "pages header format")
            c.check('"title":"All Pages"' in lines[0], "pages header title non-empty")
            c.eq(len(lines) - 1, len(pkg["pages_entries"]), "pages line count == entries")
            for e in pkg["pages_entries"]:
                c.check(e["url"] != "", "page url non-empty")
                c.check(e["ts"] != "", "page ts non-empty")
                c.check(e["title"] != "", "page title non-empty")
            if pkg["cdxj_entries"]:
                c.check(pkg["cdxj_text"].endswith("\n"), "cdxj text trailing newline")
            else:
                c.eq(pkg["cdxj_text"], "", "empty cdxj text")
            res = model_verify_wacz_package(pkg)
            c.eq(res[0], "Ok", "verify_wacz accepts package")
            insp = res[1]
            c.eq(insp["entry_count"], 5, "verify entry_count 5")
            c.eq(insp["resource_count"], 3, "verify resource_count 3")
            c.eq(insp["archive_paths"], [pkg["warc_path"]], "verify archive_paths")
            c.eq(insp["index_paths"], [pkg["index_path"]], "verify index_paths")
            c.eq(insp["page_count"], len(pkg["pages_entries"]), "verify page_count")
            c.eq(insp["cdxj_entry_count"], len(pkg["cdxj_entries"]), "verify cdxj_entry_count")
            c.eq(insp["range_verified_records"], insp["cdxj_entry_count"], "range_verified == cdxj_entry_count")
            c.eq(insp["wacz_version"], "1.1.1", "verify wacz_version")
            c.eq(insp["title"], "moon-warc archive", "verify title")

    # Empty mainPageUrl/mainPageDate are emitted by package_wacz but rejected by verify_wacz.
    for key in ("main_page_url", "main_page_date"):
        c.case()
        kwargs = {key: ""}
        pkg = model_package_wacz([], warc_gz_len=10, **kwargs)
        res = model_verify_wacz_package(pkg)
        c.eq(res[0], "Err", "verify rejects empty main page field")
        c.eq(res[1], "mainPageUrl" if key == "main_page_url" else "mainPageDate", "empty main page field error")
    c.counterexample(
        "W1-CE1",
        "package_wacz writes mainPageUrl/mainPageDate whenever Some(u)/Some(d), including empty or "
        "whitespace-only strings, but verify_wacz rejects non-empty-trimmed values; package_wacz "
        "output is not always accepted by verify_wacz",
        {"main_page_url": "", "verify_error": "datapackage.json mainPageUrl must be a non-empty string"},
    )


# ---------------------------------------------------------------------------
# W2: verify_wacz limits, ranges, slices, CLI load drift
# ---------------------------------------------------------------------------

def model_cumulative_index(lengths: list[int], max_idx: int = VERIFY_MAX_INDEX_BYTES):
    cumulative = 0
    for length in lengths:
        rem = max_idx - cumulative
        if rem < 0 or length > rem:
            return ("Err", cumulative)
        cumulative += length
    return ("Ok", cumulative)


def check_verify_wacz_limits(c: Checker) -> None:
    # Cumulative index limit.
    for lengths in itertools.product([0, 1, 5, 10], repeat=3):
        for max_idx in (0, 5, 10, 15):
            c.case()
            res = model_cumulative_index(list(lengths), max_idx)
            total = sum(lengths)
            if res[0] == "Ok":
                c.check(total <= max_idx, "accepted cumulative <= limit")
                c.eq(res[1], total, "accepted cumulative == sum")
            else:
                c.check(total > max_idx, "rejected implies sum > limit")
    c.case()
    c.eq(model_cumulative_index([VERIFY_MAX_INDEX_BYTES])[0], "Ok", "exact 128MiB index accepted")
    c.eq(model_cumulative_index([VERIFY_MAX_INDEX_BYTES + 1])[0], "Err", "128MiB+1 index rejected")
    c.eq(model_cumulative_index([VERIFY_MAX_INDEX_BYTES - 1, 1])[0], "Ok", "split exact limit accepted")
    c.eq(model_cumulative_index([VERIFY_MAX_INDEX_BYTES - 1, 2])[0], "Err", "split over limit rejected")

    # Extract limits: STORE archive uses raw.length(); DEFLATE/non-archive 64MiB.
    def extract_limit(path: str, method: int, raw_len: int) -> int:
        if path.startswith("archive/") and method == 0:
            return raw_len
        return VERIFY_NON_ARCHIVE_EXTRACT_LIMIT

    for path, method, raw_len, data_len in [
        ("archive/data.warc.gz", 0, 100, 100),
        ("archive/data.warc.gz", 0, 70000000, 70000000),
        ("archive/data.warc.gz", 8, 70000000, 70000000),
        ("indexes/index.cdx", 0, 70000000, 70000000),
        ("pages/pages.jsonl", 0, 70000000, 70000000),
    ]:
        c.case()
        limit = extract_limit(path, method, raw_len)
        verify_ok = data_len <= limit
        cli_ok = data_len <= CLI_EXTRACT_LIMIT
        if path.startswith("archive/") and method == 0 and raw_len > CLI_EXTRACT_LIMIT:
            c.eq(verify_ok, True, "verify accepts >64MiB STORE archive")
            c.eq(cli_ok, False, "CLI default extract_view rejects >64MiB STORE archive")
        if path.startswith("archive/") and method != 0 and data_len > VERIFY_NON_ARCHIVE_EXTRACT_LIMIT:
            c.eq(verify_ok, False, "verify rejects >64MiB DEFLATE archive")
    c.counterexample(
        "W2-CE1",
        "verify_wacz extracts STORE archive/ resources with max_output_bytes = raw.length() (unbounded), "
        "but CLI load_wacz calls archive.extract_view(archive_path) with the default 64 MiB limit, so a "
        "STORE WACZ with a >64 MiB archive verifies successfully while CLI inspect/validate/index/clean fail",
        {"archive_bytes": 70000000, "verify_limit": 70000000, "cli_limit": CLI_EXTRACT_LIMIT},
    )

    # WARC slice limits: verify_wacz uses slice.length() for header and payload; CLI uses 64KiB/64MiB.
    def slice_ok(header_len: int, payload_len: int, slice_len: int, verify: bool) -> bool:
        if verify:
            return header_len <= slice_len and payload_len <= slice_len
        return header_len <= 65536 and payload_len <= 67108864

    for header_len, payload_len in [
        (100, 100), (65536, 100), (65537, 100), (100, 67108864), (100, 67108865),
    ]:
        slice_len = header_len + payload_len
        c.case()
        v = slice_ok(header_len, payload_len, slice_len, True)
        cli = slice_ok(header_len, payload_len, slice_len, False)
        c.eq(v, True, "verify slice limits scale with slice length")
        if not cli:
            c.eq(v, True, "verify accepts slice CLI rejects")
    c.counterexample(
        "W2-CE2",
        "verify_wacz validate_wacz_warc_slice sets max_header_bytes = max_payload_bytes = slice.length(), "
        "while CLI scan_warc_stream uses ReaderLimits defaults (64 KiB header / 64 MiB payload); a WACZ "
        "whose WARC record exceeds those defaults passes verify_wacz but fails CLI validate/inspect",
        {"header_bytes": 65537, "payload_bytes": 67108865, "verify_limits": "slice.length()", "cli_limits": [65536, 67108864]},
    )

    # CDXJ range bounds: offset >= 0, length > 0, offset + length <= archive_size.
    def range_ok(off: int, length: int, size: int) -> bool:
        return off >= 0 and length > 0 and off <= size and length <= size - off

    for off in (-1, 0, 1, 5, 10, 11):
        for length in (-1, 0, 1, 5, 10, 11):
            for size in (0, 1, 5, 10):
                c.case()
                ok = range_ok(off, length, size)
                if ok:
                    c.check(off >= 0 and length > 0 and off + length <= size, "accepted range bounds")
                if off >= 0 and length > 0 and off + length <= size:
                    c.eq(ok, True, "in-bounds range accepted")
    c.case()
    c.eq(range_ok(0, I64_MAX, I64_MAX), True, "i64 max range accepted without overflow")
    c.eq(range_ok(1, I64_MAX, I64_MAX), False, "i64 max overflow rejected")

    # Gzip slice checks.
    def gzip_slice_ok(path_gz: bool, magic: bool, decompress_ok: bool, next_pos: int,
                      slice_len: int, starts_warc: bool, parse_ok: bool) -> bool:
        if path_gz and not magic:
            return False
        if magic:
            return decompress_ok and next_pos == slice_len and starts_warc and parse_ok
        return starts_warc and parse_ok

    for path_gz, magic, decompress_ok, next_pos, slice_len, starts_warc, parse_ok in itertools.product(
        (False, True), (False, True), (False, True), (0, 5, 10), (5, 10), (False, True), (False, True)
    ):
        c.case()
        ok = gzip_slice_ok(path_gz, magic, decompress_ok, next_pos, slice_len, starts_warc, parse_ok)
        if ok:
            c.check(starts_warc, "accepted slice starts with WARC/")
            if magic:
                c.check(decompress_ok and next_pos == slice_len, "accepted gzip slice single member")
            if path_gz:
                c.check(magic, "accepted .gz slice has gzip magic")
        if path_gz and not magic:
            c.eq(ok, False, ".gz slice without magic rejected")


# ---------------------------------------------------------------------------
# W3: verify_wacz vs remote manifest validation drift
# ---------------------------------------------------------------------------

def verify_manifest(scenario: dict) -> tuple[str, str]:
    if scenario["dp_dup_keys"]:
        return ("Err", "datapackage.json is not valid JSON (duplicate keys)")
    if scenario["dd_dup_keys"]:
        return ("Err", "datapackage-digest.json is not valid JSON (duplicate keys)")
    if scenario["pages_dup_keys"]:
        return ("Err", "invalid JSON in pages/pages.jsonl (duplicate keys)")
    if scenario["cdxj_dup_keys"]:
        return ("Err", "invalid JSON payload in WACZ CDXJ line (duplicate keys)")
    if scenario["profile"] != "data-package":
        return ("Err", "profile")
    wv = scenario["wacz_version"]
    if not isinstance(wv, str) or not wv.strip():
        return ("Err", "wacz_version")
    title = scenario["title"]
    if title is not None and not isinstance(title, str):
        return ("Err", "title")
    for key in ("mainPageUrl", "mainPageDate"):
        val = scenario[key]
        if val is not None and (not isinstance(val, str) or not val.strip()):
            return ("Err", key)
    if scenario["resource_name"] != "ok":
        return ("Err", "resource_name")
    if scenario["pages_title"] not in (None, "x"):
        return ("Err", "pages_title")
    if scenario["cdxj_timestamp"] not in ("valid", "invalid_date", "short", "non_digit"):
        return ("Err", "cdxj_timestamp")
    if scenario["cdxj_url"] != "ok":
        return ("Err", "cdxj_url")
    if scenario["cdxj_status"] not in ("ok", "string_ok"):
        return ("Err", "cdxj_status")
    if scenario["index_bytes"] > VERIFY_MAX_INDEX_BYTES:
        return ("Err", "index_limit")
    if scenario["non_archive_bytes"] > VERIFY_NON_ARCHIVE_EXTRACT_LIMIT:
        return ("Err", "non_archive_limit")
    return ("Ok", "ok")


def remote_manifest(scenario: dict) -> tuple[str, str]:
    if scenario["profile"] != "data-package":
        return ("Err", "profile")
    wv = scenario["wacz_version"]
    if not isinstance(wv, str) or wv == "":
        return ("Err", "wacz_version")
    # title non-string ignored; mainPageUrl/mainPageDate ignored; resource name ignored.
    if scenario["pages_title"] not in (None, "x", 123):
        return ("Err", "pages_title")
    if scenario["cdxj_timestamp"] != "valid":
        return ("Err", "cdxj_timestamp")
    if scenario["cdxj_url"] == "missing":
        return ("Err", "cdxj_url")
    if scenario["cdxj_status"] not in ("ok", "string_ok"):
        return ("Err", "cdxj_status")
    if scenario["index_bytes"] > REMOTE_DEFAULT_MAX_TOTAL_INDEX_BYTES:
        return ("Err", "index_limit")
    if scenario["non_archive_bytes"] > REMOTE_DEFAULT_MAX_MANIFEST_BYTES:
        return ("Err", "manifest_limit")
    return ("Ok", "ok")


def base_scenario() -> dict:
    return {
        "dp_dup_keys": False,
        "dd_dup_keys": False,
        "pages_dup_keys": False,
        "cdxj_dup_keys": False,
        "profile": "data-package",
        "wacz_version": "1.1.1",
        "title": "x",
        "mainPageUrl": None,
        "mainPageDate": None,
        "resource_name": "ok",
        "pages_title": None,
        "cdxj_timestamp": "valid",
        "cdxj_url": "ok",
        "cdxj_status": "ok",
        "index_bytes": 100,
        "non_archive_bytes": 100,
        "archive_compression": "store",
    }


def check_manifest_drift(c: Checker) -> None:
    base = base_scenario()
    c.case()
    c.eq(verify_manifest(base)[0], "Ok", "baseline verify accepts")
    c.eq(remote_manifest(base)[0], "Ok", "baseline remote accepts")

    mutations = {
        "W3-CE1": ("title", 123, "verify rejects non-string title; remote ignores it"),
        "W3-CE2": ("dp_dup_keys", True, "verify rejects duplicate JSON keys; remote @json.parse accepts them"),
        "W3-CE3": ("wacz_version", "   ", "verify trims wacz_version; remote only checks non-empty"),
        "W3-CE4": ("mainPageUrl", "", "verify validates mainPageUrl; remote ignores it"),
        "W3-CE5": ("resource_name", "missing", "verify requires resource name; remote ignores it"),
        "W3-CE6": ("pages_title", 123, "verify rejects non-string pages title; remote ignores it"),
        "W3-CE7": ("cdxj_timestamp", "invalid_date", "verify does not validate CDXJ timestamp; remote parse_line does"),
        "W3-CE8": ("cdxj_url", "empty", "verify rejects empty CDXJ url; remote parse_line accepts empty string"),
        "W3-CE9": ("cdxj_dup_keys", True, "verify rejects duplicate CDXJ JSON keys; remote accepts them"),
        "W3-CE10": ("index_bytes", REMOTE_DEFAULT_MAX_TOTAL_INDEX_BYTES + 1,
                    "verify allows 128 MiB cumulative index; remote default limit is 64 MiB"),
        "W3-CE11": ("non_archive_bytes", REMOTE_DEFAULT_MAX_MANIFEST_BYTES + 1,
                    "verify allows 64 MiB non-archive resource; remote default max_manifest_bytes is 16 MiB"),
    }
    for code, (field, value, desc) in mutations.items():
        c.case()
        sc = dict(base)
        sc[field] = value
        v = verify_manifest(sc)
        r = remote_manifest(sc)
        c.check(v[0] != r[0], f"{code}: expected drift")
        c.counterexample(code, desc, {"field": field, "value": value, "verify": v, "remote": r})

    # Additional drift dimensions.
    for field, value, code, desc in [
        ("dd_dup_keys", True, "W3-CE2b", "verify rejects duplicate datapackage-digest keys; remote accepts"),
        ("pages_dup_keys", True, "W3-CE2c", "verify rejects duplicate pages.jsonl keys; remote accepts"),
        ("mainPageDate", "   ", "W3-CE4b", "verify rejects whitespace mainPageDate; remote ignores it"),
        ("mainPageUrl", 123, "W3-CE4c", "verify rejects non-string mainPageUrl; remote ignores it"),
    ]:
        c.case()
        sc = dict(base)
        sc[field] = value
        v = verify_manifest(sc)
        r = remote_manifest(sc)
        c.check(v[0] != r[0], f"{code}: expected drift")
        c.counterexample(code, desc, {"field": field, "value": value, "verify": v, "remote": r})

    # DEFLATE archive: verify_wacz supports it; remote index accepts but replay rejects.
    c.case()
    sc = dict(base)
    sc["archive_compression"] = "deflate"
    c.eq(verify_manifest(sc)[0], "Ok", "verify accepts DEFLATE archive")
    c.eq(remote_manifest(sc)[0], "Ok", "remote index accepts DEFLATE archive")
    c.counterexample(
        "W3-CE12",
        "verify_wacz supports DEFLATE archive/ resources and range slicing from extracted buffers, "
        "but WaczRemoteSession::request_replay_entry rejects any archive with compression_method != 0",
        {"archive_compression": "deflate", "verify": "Ok", "remote_replay": "Err requires PKWARE STORE"},
    )

    # Limits constants drift.
    c.case()
    c.eq(VERIFY_MAX_INDEX_BYTES, 134217728, "verify index limit 128MiB")
    c.eq(REMOTE_DEFAULT_MAX_TOTAL_INDEX_BYTES, 67108864, "remote default index limit 64MiB")
    c.eq(VERIFY_NON_ARCHIVE_EXTRACT_LIMIT, 67108864, "verify non-archive extract limit 64MiB")
    c.eq(REMOTE_DEFAULT_MAX_MANIFEST_BYTES, 16777216, "remote default manifest limit 16MiB")
    c.eq(REMOTE_DEFAULT_MAX_REPLAY_COMPRESSED, 33554432, "remote replay compressed limit 32MiB")
    c.counterexample(
        "W3-CE13",
        "verify_wacz and WaczRemoteSession use different default limits: cumulative index 128 MiB vs "
        "64 MiB, non-archive resource 64 MiB vs max_manifest_bytes 16 MiB, and remote replay caps a "
        "single compressed member at 32 MiB",
        {"verify_index": VERIFY_MAX_INDEX_BYTES, "remote_index": REMOTE_DEFAULT_MAX_TOTAL_INDEX_BYTES,
         "verify_resource": VERIFY_NON_ARCHIVE_EXTRACT_LIMIT, "remote_manifest": REMOTE_DEFAULT_MAX_MANIFEST_BYTES,
         "remote_replay_compressed": REMOTE_DEFAULT_MAX_REPLAY_COMPRESSED},
    )


# ---------------------------------------------------------------------------
# W6: remote_normalize_cdxj_digest ambiguity
# ---------------------------------------------------------------------------

def remote_normalize_cdxj_digest(raw: str) -> str:
    clean = raw.strip()
    if ":" in clean:
        return clean
    if len(clean) in (32, 40):
        return "sha1:" + clean
    if len(clean) in (52, 56, 64):
        return "sha256:" + clean
    return clean


def parse_normalized_digest_ok(raw: str) -> bool:
    norm = remote_normalize_cdxj_digest(raw)
    if ":" not in norm:
        return False
    algo, val = norm.split(":", 1)
    algo = algo.strip().lower()
    val = val.strip()
    if not algo or not val:
        return False
    if algo == "md5":
        if len(val) == 32:
            return all(ch in "0123456789abcdefABCDEF" for ch in val) or all(
                ch in "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567abcdefghijklmnopqrstuvwxyz234567" for ch in val
            )
        if len(val) in (26, 22, 24):
            return True
        return False
    if algo in ("sha1", "sha-1"):
        if len(val) == 40:
            return all(ch in "0123456789abcdefABCDEF" for ch in val)
        if len(val) == 32:
            return all(ch in "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567abcdefghijklmnopqrstuvwxyz234567" for ch in val)
        if len(val) in (27, 28):
            return True
        return False
    if algo in ("sha256", "sha-256"):
        if len(val) == 64:
            return all(ch in "0123456789abcdefABCDEF" for ch in val)
        if len(val) == 52:
            return all(ch in "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567abcdefghijklmnopqrstuvwxyz234567" for ch in val)
        if len(val) in (43, 44):
            return True
        return False
    return True


def check_digest_normalize(c: Checker) -> None:
    # Bare MD5 hex (32 chars) is normalized as sha1:, not md5:.
    md5_hex = "d41d8cd98f00b204e9800998ecf8427e"
    c.case()
    c.eq(len(md5_hex), 32, "md5 hex length")
    c.eq(remote_normalize_cdxj_digest(md5_hex), "sha1:" + md5_hex, "32-char bare digest prefixed sha1")
    c.eq(parse_normalized_digest_ok(md5_hex), False, "bare MD5 hex fails parse as sha1 Base32")
    c.counterexample(
        "W6-CE1",
        "remote_normalize_cdxj_digest prefixes any bare 32-char digest with 'sha1:', so a bare MD5 hex "
        "digest is misread as Base32 SHA-1 and fails parse (or is compared as SHA-1), never as MD5",
        {"raw": md5_hex, "normalized": remote_normalize_cdxj_digest(md5_hex), "parse_ok": False},
    )
    # Bare 56-char digest is prefixed sha256: but sha256 parser accepts 52/43/44/64 only.
    raw56 = "A" * 56
    c.case()
    c.eq(remote_normalize_cdxj_digest(raw56), "sha256:" + raw56, "56-char bare digest prefixed sha256")
    c.eq(parse_normalized_digest_ok(raw56), False, "56-char bare digest fails sha256 parse")
    c.counterexample(
        "W6-CE2",
        "remote_normalize_cdxj_digest prefixes 56-char bare digests with 'sha256:', but parse_warc_digest "
        "accepts only 52 Base32 / 43-44 Base64 / 64 hex for sha256, so the normalized digest fails parse",
        {"raw_length": 56, "normalized_prefix": "sha256:", "parse_ok": False},
    )
    # Valid forms roundtrip.
    for raw in ["md5:" + md5_hex, "sha1:" + "A" * 32, "sha256:" + "A" * 52, "sha256:" + "a" * 64]:
        c.case()
        c.eq(parse_normalized_digest_ok(raw), True, "valid explicit digest parses")


# ---------------------------------------------------------------------------
# W4: WaczRemoteSession accounting state machine
# ---------------------------------------------------------------------------

class RemoteSessionModel:
    def __init__(self, total_size: int, limits: dict):
        self.total_size = total_size
        self.limits = limits
        self.phase = "AwaitTail"
        self.tail_len = min(total_size, 65664)
        self.cd_len = 0
        self.planned_wire = 0
        self.planned_comp = 0
        self.planned_uncomp = 0
        self.planned_reqs = 0
        self.fetched_wire = 0
        self.fetched_manifest = 0
        self.fetched_bytes = 0
        self.request_count = 0
        self.round_trips = 0
        self.pending_replay = None
        self.failed = None
        self.remaining = 0
        self.manifest_reqs: dict[str, tuple[int, int]] = {}
        self.received: set[str] = set()
        self.attempted: set[str] = set()
        self.retried: set[str] = set()
        self.retry_round_counted = False
        self.ready = False

    def max_total_manifest(self) -> int:
        if self.limits["max_manifest_bytes"] > I64_MAX // 4:
            return I64_MAX
        return self.limits["max_manifest_bytes"] * 4

    def fail(self, err: str):
        self.phase = "Failed"
        self.failed = err
        return ("Err", err)

    def add_manifest_request(self, tag: str, wire_len: int):
        if tag in self.manifest_reqs:
            return ("Ok", None)
        if self.planned_reqs >= self.limits["max_manifest_requests"]:
            return self.fail("max_manifest_requests")
        if wire_len > self.limits["max_manifest_bytes"]:
            return self.fail("max_manifest_bytes")
        max_total = self.max_total_manifest()
        if wire_len > max_total - self.planned_wire:
            return self.fail("total_manifest_wire")
        self.planned_wire += wire_len
        self.planned_reqs += 1
        self.manifest_reqs[tag] = (wire_len, 0)
        return ("Ok", None)

    def queue_file(self, name: str, comp: int, uncomp: int):
        if comp > self.limits["max_manifest_bytes"]:
            return self.fail("manifest_compressed")
        if uncomp > self.limits["max_total_index_bytes"]:
            return self.fail("index_uncompressed")
        tag = "file:" + name
        if tag in self.manifest_reqs:
            return ("Ok", None)
        max_total = self.max_total_manifest()
        if comp > max_total - self.planned_comp:
            return self.fail("total_manifest_compressed")
        if uncomp > max_total - self.planned_uncomp:
            return self.fail("total_manifest_uncompressed")
        hdr_est = 30 + len(name)
        wire_len = hdr_est + comp
        res = self.add_manifest_request(tag, wire_len)
        if res[0] == "Ok":
            self.planned_comp += comp
            self.planned_uncomp += uncomp
            self.manifest_reqs[tag] = (wire_len, uncomp)
        return res

    def on_cd_ready(self):
        self.planned_wire = 0
        self.planned_comp = 0
        self.planned_uncomp = 0
        self.fetched_wire = 0
        self.fetched_manifest = 0
        self.planned_reqs = 0
        self.manifest_reqs = {}
        self.received = set()
        self.attempted = set()
        self.retried = set()
        self.retry_round_counted = False
        for name, comp, uncomp in [
            ("datapackage.json", 100, 200),
            ("datapackage-digest.json", 50, 100),
            ("pages/pages.jsonl", 80, 150),
        ]:
            res = self.queue_file(name, comp, uncomp)
            if res[0] != "Ok":
                return res
        self.remaining = len(self.manifest_reqs)
        self.phase = "AwaitManifests"
        return ("Ok", None)

    def supply_tail(self, start: int, length: int):
        if self.phase == "Failed":
            return ("Err", self.failed)
        if self.phase != "AwaitTail":
            return ("Err", "phase")
        if start != 0:
            return self.fail("tail_start")
        if length != self.tail_len:
            return self.fail("tail_len")
        self.fetched_bytes += length
        self.request_count += 1
        self.round_trips += 1
        self.cd_len = 10
        return self.on_cd_ready()

    def supply_cd(self, start: int, length: int):
        if self.phase == "Failed":
            return ("Err", self.failed)
        if self.phase != "AwaitCd":
            return ("Err", "phase")
        if start != 0 or length != self.cd_len:
            return self.fail("cd_range")
        self.fetched_bytes += length
        self.request_count += 1
        self.round_trips += 1
        return self.on_cd_ready()

    def supply_manifest(self, tag: str, data_len: int):
        if self.phase == "Failed":
            return ("Err", self.failed)
        if self.phase != "AwaitManifests":
            return ("Err", "phase")
        if tag not in self.manifest_reqs:
            return ("Err", "unexpected_tag")
        if tag in self.received:
            return ("Err", "duplicate_tag")
        wire_len, plain_len = self.manifest_reqs[tag]
        if data_len != wire_len:
            return self.fail("range_mismatch")
        self.fetched_bytes += data_len
        self.request_count += 1
        self.attempted.add(tag)
        max_total = self.max_total_manifest()
        if data_len > max_total - self.fetched_wire:
            return self.fail("fetched_wire_limit")
        self.fetched_wire += data_len
        if tag.startswith("file:"):
            if plain_len > max_total - self.fetched_manifest:
                return self.fail("fetched_manifest_limit")
            self.fetched_manifest += plain_len
        self.received.add(tag)
        self.remaining -= 1
        if self.remaining == 0:
            self.round_trips += 1
            self.phase = "Ready"
            self.ready = True
        return ("Ok", None)

    def retry_manifest(self, tag: str, new_wire_len: int):
        if self.phase == "Failed":
            return ("Err", self.failed)
        if self.phase != "AwaitManifests":
            return ("Err", "phase")
        if tag not in self.manifest_reqs or tag not in self.attempted or tag in self.received or tag in self.retried:
            return ("Err", "retry_tag")
        if self.planned_reqs >= self.limits["max_manifest_requests"]:
            return self.fail("retry_requests")
        if new_wire_len > self.limits["max_manifest_bytes"]:
            return self.fail("retry_manifest_bytes")
        max_total = self.max_total_manifest()
        if new_wire_len > max_total - self.planned_wire:
            return self.fail("retry_wire")
        self.planned_wire += new_wire_len
        self.planned_reqs += 1
        _, plain_len = self.manifest_reqs[tag]
        self.manifest_reqs[tag] = (new_wire_len, plain_len)
        self.retried.add(tag)
        if not self.retry_round_counted:
            self.round_trips += 1
            self.retry_round_counted = True
        return ("Ok", None)

    def request_replay(self, entry_len: int):
        if self.phase == "Failed":
            return ("Err", self.failed)
        if self.phase != "Ready":
            return ("Err", "not_ready")
        if self.pending_replay is not None:
            return ("Err", "pending_replay")
        if entry_len > self.limits["max_replay_compressed_bytes"]:
            return ("Err", "replay_compressed_limit")
        self.pending_replay = entry_len
        return ("Ok", None)

    def supply_replay(self, data_len: int):
        if self.pending_replay is None:
            return ("Err", "no_pending_replay")
        pending_len = self.pending_replay
        self.pending_replay = None
        if data_len != pending_len:
            return ("Err", "replay_range_mismatch")
        if data_len > self.limits["max_replay_compressed_bytes"]:
            return ("Err", "replay_compressed_limit")
        self.fetched_bytes += data_len
        self.request_count += 1
        self.round_trips += 1
        return ("Ok", None)

    def cancel_replay(self):
        self.pending_replay = None
        return ("Ok", None)

    def fail_op(self):
        if self.phase == "Failed":
            return ("Err", self.failed)
        if self.phase == "Ready":
            return ("Err", "noop")
        return self.fail("forced")

    def supply_range_any(self):
        if self.phase == "Failed":
            return ("Err", self.failed)
        if self.phase == "Ready":
            return ("Err", "already_ready")
        return ("Err", "phase")

    def stats(self) -> dict:
        total = self.total_size
        if total <= 0:
            pct = 0.0
        else:
            pct = (1.0 - self.fetched_bytes / total) * 100.0
            if pct < 0.0:
                pct = 0.0
        return {
            "total_archive_bytes": total,
            "fetched_bytes": self.fetched_bytes,
            "request_count": self.request_count,
            "round_trips": self.round_trips,
            "bandwidth_saved_pct": pct,
        }


def check_remote_accounting(c: Checker) -> None:
    default_limits = {
        "max_cd_bytes": 16777216,
        "max_manifest_bytes": 16777216,
        "max_manifest_requests": 256,
        "max_total_index_bytes": 67108864,
        "max_replay_compressed_bytes": 33554432,
        "max_replay_uncompressed_bytes": 67108864,
        "max_http_gzip_bytes": 67108864,
    }
    small_limits = {
        "max_cd_bytes": 10,
        "max_manifest_bytes": 1000,
        "max_manifest_requests": 4,
        "max_total_index_bytes": 1000,
        "max_replay_compressed_bytes": 50,
        "max_replay_uncompressed_bytes": 100,
        "max_http_gzip_bytes": 100,
    }
    tight_limits = {
        "max_cd_bytes": 10,
        "max_manifest_bytes": 1000,
        "max_manifest_requests": 2,
        "max_total_index_bytes": 1000,
        "max_replay_compressed_bytes": 50,
        "max_replay_uncompressed_bytes": 100,
        "max_http_gzip_bytes": 100,
    }

    def apply_op(s: RemoteSessionModel, op: str):
        if op == "tail_ok":
            return s.supply_tail(0, s.tail_len)
        if op == "tail_badlen":
            return s.supply_tail(0, s.tail_len + 1)
        if op == "cd_ok":
            return s.supply_cd(0, s.cd_len)
        if op == "manifest_ok":
            if s.phase == "AwaitManifests":
                for tag in s.manifest_reqs:
                    if tag not in s.received:
                        return s.supply_manifest(tag, s.manifest_reqs[tag][0])
            return ("Err", "noop")
        if op == "manifest_badlen":
            if s.phase == "AwaitManifests":
                for tag in s.manifest_reqs:
                    if tag not in s.received:
                        return s.supply_manifest(tag, s.manifest_reqs[tag][0] + 1)
            return ("Err", "noop")
        if op == "manifest_dup":
            if s.phase == "AwaitManifests" and s.received:
                tag = next(iter(s.received))
                return s.supply_manifest(tag, s.manifest_reqs[tag][0])
            return ("Err", "noop")
        if op == "retry":
            if s.phase == "AwaitManifests":
                for tag in s.manifest_reqs:
                    if tag in s.attempted and tag not in s.received and tag not in s.retried:
                        return s.retry_manifest(tag, s.manifest_reqs[tag][0] + 10)
            return ("Err", "noop")
        if op == "replay_req":
            return s.request_replay(40)
        if op == "replay_ok":
            if s.pending_replay is not None:
                return s.supply_replay(s.pending_replay)
            return ("Err", "noop")
        if op == "replay_badlen":
            if s.pending_replay is not None:
                return s.supply_replay(s.pending_replay + 1)
            return ("Err", "noop")
        if op == "cancel":
            return s.cancel_replay()
        if op == "fail":
            return s.fail_op()
        if op == "supply_any":
            return s.supply_range_any()
        raise ValueError(op)

    ops = [
        "tail_ok", "tail_badlen", "cd_ok", "manifest_ok", "manifest_badlen",
        "manifest_dup", "retry", "replay_req", "replay_ok", "replay_badlen",
        "cancel", "fail", "supply_any",
    ]

    def check_state(s: RemoteSessionModel, c: Checker):
        max_total = s.max_total_manifest()
        c.check(s.planned_wire <= max_total, "planned wire <= max_total_manifest")
        c.check(s.planned_comp <= max_total, "planned compressed <= max_total_manifest")
        c.check(s.planned_uncomp <= max_total, "planned uncompressed <= max_total_manifest")
        c.check(s.planned_reqs <= s.limits["max_manifest_requests"], "planned requests <= max_manifest_requests")
        c.check(s.fetched_wire <= s.planned_wire, "fetched manifest wire <= planned wire")
        c.check(s.fetched_wire <= max_total, "fetched manifest wire <= max_total_manifest")
        c.check(s.fetched_manifest <= s.planned_uncomp, "fetched manifest bytes <= planned uncompressed")
        c.check(s.fetched_manifest <= max_total, "fetched manifest bytes <= max_total_manifest")
        c.check(s.fetched_bytes >= 0, "fetched_bytes non-negative")
        c.check(s.request_count >= 0, "request_count non-negative")
        c.check(0 <= s.round_trips <= s.request_count, "0 <= round_trips <= request_count")
        st = s.stats()
        c.eq(st["fetched_bytes"], s.fetched_bytes, "stats fetched_bytes")
        c.eq(st["request_count"], s.request_count, "stats request_count")
        c.eq(st["round_trips"], s.round_trips, "stats round_trips")
        c.check(0.0 <= st["bandwidth_saved_pct"] <= 100.0, "bandwidth_saved_pct in [0,100]")
        if s.total_size <= 0:
            c.eq(st["bandwidth_saved_pct"], 0.0, "zero total size pct 0")
        else:
            expected = max(0.0, (1.0 - s.fetched_bytes / s.total_size) * 100.0)
            c.check(abs(st["bandwidth_saved_pct"] - expected) < 1e-9, "pct formula")
        if s.phase == "AwaitManifests":
            c.check(s.remaining >= 1, "AwaitManifests remaining >= 1")
        if s.phase == "Ready":
            c.eq(s.remaining, 0, "Ready remaining 0")
        if s.phase == "Failed":
            c.check(s.failed is not None, "Failed has error")

    for limits in (default_limits, small_limits, tight_limits):
        for total_size in (100000, 0):
            for seq_len in (0, 1, 2, 3):
                for seq in itertools.product(ops, repeat=seq_len):
                    c.case()
                    s = RemoteSessionModel(total_size, limits)
                    check_state(s, c)
                    for op in seq:
                        prev_phase = s.phase
                        prev_failed = s.failed
                        prev_pending = s.pending_replay
                        prev_stats = (s.fetched_bytes, s.request_count, s.round_trips)
                        res = apply_op(s, op)
                        check_state(s, c)
                        if prev_phase == "Failed":
                            c.eq(s.phase, "Failed", "FailedState sticky")
                            c.eq(s.failed, prev_failed, "FailedState error sticky")
                            if op != "cancel":
                                c.eq(res[0], "Err", "FailedState returns Err")
                        if op == "replay_req" and prev_pending is not None:
                            c.eq(res[0], "Err", "single-flight replay rejects second request")
                            c.eq(s.pending_replay, prev_pending, "pending replay unchanged")
                        if op == "replay_badlen" and prev_pending is not None:
                            c.eq(res[0], "Err", "wrong-size replay rejected")
                            c.eq(s.pending_replay, None, "wrong-size replay clears pending")
                            c.eq((s.fetched_bytes, s.request_count, s.round_trips), prev_stats,
                                 "wrong-size replay does not inflate stats")
                        if op == "manifest_dup":
                            c.eq(res[0], "Err", "duplicate manifest tag rejected")
                            c.eq((s.fetched_bytes, s.request_count, s.round_trips), prev_stats,
                                 "duplicate manifest tag does not inflate stats")
                        if op == "supply_any" and prev_phase in ("Ready", "Failed"):
                            c.eq(res[0], "Err", "supply_range in Ready/Failed rejected")
                            c.eq((s.fetched_bytes, s.request_count, s.round_trips), prev_stats,
                                 "supply_range in Ready/Failed does not inflate stats")
                        if op == "replay_req" and prev_phase == "Ready" and prev_pending is None and res[0] == "Ok":
                            c.eq(s.pending_replay, 40, "pending replay recorded")
                        if op == "cancel":
                            c.eq(s.pending_replay, None, "cancel clears pending")
                        if op == "manifest_ok" and res[0] == "Ok" and s.phase == "Ready":
                            c.eq(s.remaining, 0, "Ready after last manifest")
                        if op == "retry" and res[0] == "Ok":
                            c.check(s.round_trips <= s.request_count, "retry round trip bounded by requests")


# ---------------------------------------------------------------------------
# W5: remote replay acceptance invariants
# ---------------------------------------------------------------------------

def remote_replay(scenario: dict) -> tuple[str, str]:
    if scenario["record_count"] != 1:
        return ("Err", "record_count")
    if not scenario["range_len_ok"]:
        return ("Err", "range_len")
    if not scenario["compressed_limit_ok"]:
        return ("Err", "compressed_limit")
    if scenario["is_gz"] and not scenario["gzip_magic"]:
        return ("Err", "gzip_magic")
    if scenario["gzip_magic"] and not scenario["gzip_ok"]:
        return ("Err", "gzip_decode")
    if not scenario["plain_magic"]:
        return ("Err", "warc_magic")
    if not scenario["type_compatible"]:
        return ("Err", "warc_type")
    if not scenario["uri_ok"]:
        return ("Err", "uri")
    if not scenario["timestamp_ok"]:
        return ("Err", "timestamp")
    bd = scenario["block_digest"]
    if bd in ("bad", "unsupported", "invalid"):
        return ("Err", "block_digest")
    block_verified = bd == "ok"
    if scenario["segmented"]:
        return ("Err", "segmented")
    if scenario["truncated"] and not block_verified:
        return ("Err", "truncated_requires_block_digest")
    if scenario["cdxj_digest"] in ("none", "empty"):
        return ("Err", "cdxj_digest_missing")
    if scenario["cdxj_digest"] in ("invalid", "unsupported"):
        return ("Err", "cdxj_digest_invalid")
    if not scenario["mime_ok"]:
        return ("Err", "mime")
    if not scenario["http_parse_ok"]:
        return ("Err", "http_parse")

    wt = scenario["warc_type"]
    cdxj_type = scenario["cdxj_warc_type"]
    cdxj_status = scenario["cdxj_status"]
    http_status = scenario["http_status"]
    cdxj = scenario["cdxj_digest"]
    pd = scenario["payload_digest"]
    truncated = scenario["truncated"]

    cdxj_matches_entity = cdxj == "match_entity"
    cdxj_matches_raw_body = cdxj == "match_raw_body"
    cdxj_matches_record_payload = cdxj in ("match_record_payload", "match_block")

    if wt == "response" and scenario["http_media_type"]:
        if cdxj_status is not None and http_status != cdxj_status:
            return ("Err", "http_status")
        if pd in ("bad", "unsupported", "invalid"):
            return ("Err", "payload_digest")
        if truncated:
            digest_ok = block_verified and (cdxj_matches_entity or cdxj_matches_record_payload)
        elif cdxj_matches_entity or cdxj_matches_raw_body:
            digest_ok = True
        elif pd == "none" and bd == "ok":
            digest_ok = block_verified and cdxj == "match_block" and cdxj_matches_record_payload
        else:
            digest_ok = False
        if not digest_ok:
            return ("Err", "cdxj_digest_mismatch")
        return ("Ok", "ok")

    if wt in ("response", "resource", "conversion"):
        if wt == "response" and cdxj_status is not None:
            return ("Err", "http_status_non_http")
        if pd in ("bad", "unsupported", "invalid"):
            return ("Err", "payload_digest")
        if not cdxj_matches_record_payload:
            return ("Err", "cdxj_digest_mismatch")
        return ("Ok", "ok")

    if wt == "revisit":
        if pd in ("bad", "unsupported", "invalid"):
            return ("Err", "payload_digest")
        if scenario["revisit_profile"] != "present":
            return ("Err", "revisit_profile")
        if truncated and not cdxj_matches_record_payload:
            return ("Err", "truncated_revisit_digest")
        pd_matches_cdxj = pd == "ok" and cdxj in ("match_entity", "match_record_payload", "match_block")
        bd_matches_cdxj = bd == "ok" and cdxj == "match_block"
        revisit_ok = pd_matches_cdxj or (block_verified and bd_matches_cdxj)
        if not revisit_ok:
            return ("Err", "revisit_digest")
        if cdxj_status is not None and http_status != cdxj_status:
            return ("Err", "http_status")
        if scenario["revisit_body"] != "empty":
            if not block_verified:
                return ("Err", "revisit_body_requires_block_digest")
            body_matches = scenario["revisit_body"] == "nonempty_matches" and cdxj in (
                "match_entity", "match_raw_body", "match_record_payload", "match_block"
            )
            if not body_matches:
                return ("Err", "revisit_body_digest")
        elif scenario["revisit_payload"] != "empty" and not block_verified:
            return ("Err", "revisit_headers_require_block_digest")
        if scenario["revisit_payload"] != "empty":
            payload_matches = scenario["revisit_payload"] == "nonempty_matches" and cdxj in (
                "match_entity", "match_record_payload", "match_block"
            )
            if not payload_matches:
                return ("Err", "revisit_payload_digest")
        return ("Ok", "ok")

    if pd in ("bad", "unsupported", "invalid"):
        return ("Err", "payload_digest")
    if not cdxj_matches_record_payload:
        return ("Err", "cdxj_digest_mismatch")
    return ("Ok", "ok")


def base_replay_scenario() -> dict:
    return {
        "record_count": 1,
        "range_len_ok": True,
        "compressed_limit_ok": True,
        "is_gz": True,
        "gzip_magic": True,
        "gzip_ok": True,
        "plain_magic": True,
        "type_compatible": True,
        "uri_ok": True,
        "timestamp_ok": True,
        "block_digest": "ok",
        "segmented": False,
        "truncated": False,
        "cdxj_digest": "match_entity",
        "mime_ok": True,
        "http_parse_ok": True,
        "warc_type": "response",
        "cdxj_warc_type": "response",
        "cdxj_status": 200,
        "http_status": 200,
        "payload_digest": "ok",
        "http_media_type": True,
        "revisit_profile": "present",
        "revisit_body": "empty",
        "revisit_payload": "empty",
    }


def check_remote_replay(c: Checker) -> None:
    base = base_replay_scenario()
    c.case()
    c.eq(remote_replay(base)[0], "Ok", "baseline replay accepted")

    # Core exhaustive over non-revisit types.
    for wt, cdxj_type, cdxj_status, http_status, segmented, truncated, bd, pd, cdxj in itertools.product(
        ["response", "resource", "conversion", "request"],
        ["response", "resource", "conversion", "request"],
        [None, 200],
        [None, 200],
        [False, True],
        [False, True],
        ["none", "ok", "bad"],
        ["none", "ok", "bad"],
        ["none", "match_entity", "match_raw_body", "match_record_payload", "match_block", "mismatch"],
    ):
        c.case()
        sc = dict(base)
        sc.update({
            "warc_type": wt, "cdxj_warc_type": cdxj_type, "cdxj_status": cdxj_status,
            "http_status": http_status, "segmented": segmented, "truncated": truncated,
            "block_digest": bd, "payload_digest": pd, "cdxj_digest": cdxj,
        })
        sc["type_compatible"] = (
            wt == cdxj_type
            or (cdxj_type == "response" and cdxj_status is None and wt in ("resource", "conversion"))
        )
        res = remote_replay(sc)
        if res[0] == "Ok":
            c.eq(sc["record_count"], 1, "accepted record_count 1")
            c.eq(sc["segmented"], False, "accepted not segmented")
            c.eq(sc["type_compatible"], True, "accepted type compatible")
            c.eq(sc["uri_ok"], True, "accepted uri ok")
            c.eq(sc["timestamp_ok"], True, "accepted timestamp ok")
            c.check(sc["cdxj_digest"] not in ("none", "empty", "invalid", "unsupported"), "accepted cdxj digest present")
            if sc["block_digest"] != "none":
                c.eq(sc["block_digest"], "ok", "accepted block digest verified")
            if sc["truncated"]:
                c.eq(sc["block_digest"], "ok", "accepted truncated requires block digest")
            if wt == "response" and sc["http_media_type"]:
                if sc["truncated"]:
                    c.check(sc["block_digest"] == "ok" and cdxj in ("match_entity", "match_record_payload", "match_block"),
                            "accepted truncated response digest anchor")
                else:
                    c.check(cdxj in ("match_entity", "match_raw_body") or
                            (pd == "none" and bd == "ok" and cdxj == "match_block"),
                            "accepted response cdxj digest matches entity/raw body/block")
            elif wt in ("response", "resource", "conversion"):
                c.check(cdxj in ("match_record_payload", "match_block"), "accepted non-HTTP cdxj matches payload")
            else:
                c.check(cdxj in ("match_record_payload", "match_block"), "accepted other cdxj matches payload")

    # Revisit exhaustive.
    for cdxj_status, http_status, truncated, bd, pd, cdxj, profile, body, payload, http_ok in itertools.product(
        [None, 200], [None, 200], [False, True], ["none", "ok", "bad"],
        ["none", "ok", "bad"], ["none", "match_entity", "match_record_payload", "match_block", "mismatch"],
        ["none", "present", "empty"], ["empty", "nonempty_matches", "nonempty_mismatch"],
        ["empty", "nonempty_matches", "nonempty_mismatch"], [True, False],
    ):
        c.case()
        sc = dict(base)
        sc.update({
            "warc_type": "revisit", "cdxj_warc_type": "revisit", "cdxj_status": cdxj_status,
            "http_status": http_status, "truncated": truncated, "block_digest": bd,
            "payload_digest": pd, "cdxj_digest": cdxj, "revisit_profile": profile,
            "revisit_body": body, "revisit_payload": payload, "http_parse_ok": http_ok,
        })
        res = remote_replay(sc)
        if res[0] == "Ok":
            c.eq(sc["revisit_profile"], "present", "accepted revisit profile present")
            c.eq(sc["segmented"], False, "accepted revisit not segmented")
            c.check(sc["cdxj_digest"] not in ("none", "empty", "invalid", "unsupported"), "accepted revisit cdxj digest")
            if sc["truncated"]:
                c.check(cdxj in ("match_record_payload", "match_block"), "accepted truncated revisit cdxj matches payload")
            if body != "empty":
                c.eq(bd, "ok", "accepted revisit body requires block digest")
                c.eq(body, "nonempty_matches", "accepted revisit body matches cdxj")
            if payload != "empty":
                c.eq(payload, "nonempty_matches", "accepted revisit payload matches cdxj")

    # Targeted mutations on baseline.
    mutations = [
        ("record_count", 2, "record_count"),
        ("range_len_ok", False, "range_len"),
        ("compressed_limit_ok", False, "compressed_limit"),
        ("is_gz", True, "gzip_magic"),
        ("gzip_ok", False, "gzip_decode"),
        ("plain_magic", False, "warc_magic"),
        ("type_compatible", False, "warc_type"),
        ("uri_ok", False, "uri"),
        ("timestamp_ok", False, "timestamp"),
        ("segmented", True, "segmented"),
        ("truncated", True, "truncated_requires_block_digest"),
        ("block_digest", "bad", "block_digest"),
        ("cdxj_digest", "none", "cdxj_digest_missing"),
        ("mime_ok", False, "mime"),
        ("http_parse_ok", False, "http_parse"),
    ]
    for field, value, expected in mutations:
        c.case()
        sc = dict(base)
        sc[field] = value
        if field == "is_gz":
            sc["gzip_magic"] = False
        if field == "truncated":
            sc["block_digest"] = "none"
        res = remote_replay(sc)
        c.eq(res[0], "Err", f"mutation {field} rejected")
        c.eq(res[1], expected, f"mutation {field} error reason")


def main() -> int:
    ok = True
    ok &= run_model("wacz-sanitize", check_sanitizers)
    ok &= run_model("wacz-package-roundtrip", check_package_roundtrip)
    ok &= run_model("wacz-verify-limits", check_verify_wacz_limits)
    ok &= run_model("wacz-manifest-drift", check_manifest_drift)
    ok &= run_model("wacz-digest-normalize", check_digest_normalize)
    ok &= run_model("wacz-remote-accounting", check_remote_accounting)
    ok &= run_model("wacz-remote-replay", check_remote_replay)
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
