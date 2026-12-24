"""Executable formal model of WACZ 1.1.1 verification in pipeline/wacz.mbt.

Models:
  * is_safe_wacz_resource_path (wacz.mbt:783-808) and is_safe_bare_filename
    (811-822), checked exhaustively against a declarative path-safety spec
  * cdxj_status_valid (835-844), parse_decimal_i64 (762-780),
    wacz_hash_matches (201-213)
  * the verify_wacz (885-1459) resource-accounting / CDXJ-range state machine:
    resource extraction + bytes/hash checks, archive/index/pages classification,
    cumulative index byte limit (134217728), unlisted-ZIP-entry rejection,
    mandatory archive/index/pages presence, CDXJ line parsing, safe filename,
    verified-archive lookup, offset/length bounds, gzip magic + single-member
    decompression + WARC magic + WARC parse checks, and duplicate slice caching.

Checked invariants on every accepted state (see README.md for mapping):
  W1  every non-directory ZIP entry is accounted for in datapackage.json
  W2  accounted paths == {datapackage.json, datapackage-digest.json} union
      resource paths; resource paths are unique, safe, and never the two
      manifest files
  W3  archive/ resources, indexes/ resources with decoded text, and
      pages/pages.jsonl are all present
  W4  cumulative uncompressed index bytes <= 134217728
  W5  every archive/index/pages resource was extracted with matching byte
      length and hash; every archive path is in verified_archive_paths
  W6  every CDXJ line references a verified archive via a safe bare filename,
      with offset >= 0, length > 0, range inside the archive, and a slice that
      passed gzip/WARC validation (or is a cached duplicate of one that did)
  W7  range_verified_records <= cdxj_entry_count and every cached slice key
      was validated at least once
  W8  pages/pages.jsonl starts with format=json-pages-1.0 and every later
      non-empty line has non-empty url and ts; page_count == lines - 1
  W9  no unlisted non-directory ZIP entry can be smuggled past verification
  W10 deflated-archive CDXJ ranges satisfy off + len <= full_len (no overflow)

Run `python3 verification/formal/wacz_model.py`; `--search` is the same
bounded exhaustive search (fails fast with a concrete witness on violation).
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import io
import json
import zipfile
import zlib

from checklib import Checker, run_main

MAX_INDEX_BYTES = 134217728
MAX_MEMBER_OUTPUT = 67108864
I64_MAX = 9223372036854775807
I32_MAX = 2147483647


def is_safe_wacz_resource_path(path: str) -> bool:
    if not path or path.startswith("/") or path.endswith("/"):
        return False
    if len(path) >= 2 and path[0].isascii() and path[0].isalpha() and path[1] == ":":
        return False
    for ch in path:
        c = ord(ch)
        if c < 32 or c == 127 or (128 <= c <= 159) or c == 92:
            return False
    for seg in path.split("/"):
        if seg == "" or seg == "." or seg == "..":
            return False
    return True


def is_safe_bare_filename(fname: str) -> bool:
    if not fname or fname == "." or fname == "..":
        return False
    for ch in fname:
        c = ord(ch)
        if c < 32 or c == 127 or (128 <= c <= 159) or c == 47 or c == 92:
            return False
    return True


def ref_safe_resource_path(path: str) -> bool:
    if not path or path.startswith("/") or path.endswith("/"):
        return False
    if len(path) >= 2 and path[0].isascii() and path[0].isalpha() and path[1] == ":":
        return False
    if any(ord(ch) < 32 or 127 <= ord(ch) <= 159 or ch == "\\" for ch in path):
        return False
    return all(seg not in ("", ".", "..") for seg in path.split("/"))


def ref_safe_bare_filename(fname: str) -> bool:
    if not fname or fname in (".", ".."):
        return False
    return not any(
        ord(ch) < 32 or 127 <= ord(ch) <= 159 or ch in ("/", "\\")
        for ch in fname
    )


def parse_decimal_i64(s: str):
    trimmed = s.strip()
    if not trimmed:
        return None
    acc = 0
    for ch in trimmed:
        c = ord(ch)
        if c < 48 or c > 57:
            return None
        d = c - 48
        if acc > (I64_MAX - d) // 10:
            return None
        acc = acc * 10 + d
    return acc


def cdxj_status_valid(value) -> bool:
    """value: None for missing/null, int/float/str for a JSON value."""
    if value is None:
        return True
    if isinstance(value, bool):
        return False
    if isinstance(value, int):
        return 0 <= value <= I32_MAX
    if isinstance(value, float):
        if value != value or value in (float("inf"), float("-inf")):
            return False
        if value < 0 or value > 9007199254740991.0 or value != int(value):
            return False
        return 0 <= int(value) <= I32_MAX
    if isinstance(value, str):
        n = parse_decimal_i64(value)
        return n is not None and 0 <= n <= I32_MAX
    return False


def wacz_hash_matches(declared: str, data: bytes) -> bool:
    lower = declared.strip().lower()
    if ":" not in lower:
        return False
    algo, hex_digest = lower.split(":", 1)
    if algo == "sha256":
        return hex_digest == hashlib.sha256(data).hexdigest()
    if algo == "md5":
        return hex_digest == hashlib.md5(data).hexdigest()
    return False


class WaczModel:
    def __init__(self, max_index_bytes: int = MAX_INDEX_BYTES) -> None:
        self.max_index_bytes = max_index_bytes
        self.accounted = {"datapackage.json", "datapackage-digest.json"}
        self.seen = set()
        self.resource_paths: list[str] = []
        self.verified_resources = set()
        self.archive_paths: list[str] = []
        self.index_paths: list[str] = []
        self.index_texts: list[str] = []
        self.verified_archive_paths = set()
        self.verified_deflate_archives: dict[str, int] = {}
        self.archive_sizes: dict[str, int] = {}
        self.archive_methods: dict[str, int] = {}
        self.has_pages_jsonl = False
        self.pages_jsonl = ""
        self.page_count = 0
        self.cdxj_text = ""
        self.cumulative_index_bytes = 0
        self.cdxj_entry_count = 0
        self.range_verified_records = 0
        self.verified_slices: set[str] = set()
        self.zip_entries: list[tuple[str, int, int, int]] = []
        self.cdxj_refs: list[dict] = []
        self.error: str | None = None

    def _fail(self, msg: str) -> bool:
        if self.error is None:
            self.error = msg
        return False

    def add_resource(
        self,
        path: str,
        *,
        data_len: int,
        declared_bytes: int,
        hash_ok: bool,
        extract_ok: bool = True,
        method: int = 0,
        index_text: str | None = None,
        decompress_ok: bool = True,
        decompressed_len: int | None = None,
        pages_text: str | None = None,
    ) -> bool:
        if not path or not is_safe_wacz_resource_path(path):
            return self._fail(f"invalid WACZ resource path: {path!r}")
        if path in ("datapackage.json", "datapackage-digest.json"):
            return self._fail(f"datapackage.json resources must not list {path}")
        if path in self.seen:
            return self._fail(f"duplicate WACZ resource path: {path}")
        self.seen.add(path)
        self.accounted.add(path)
        self.resource_paths.append(path)
        if not extract_ok:
            return self._fail(f"failed extracting WACZ resource {path}")
        if declared_bytes != data_len:
            return self._fail(f"WACZ resource byte size mismatch for {path}")
        if not hash_ok:
            return self._fail(f"WACZ resource hash mismatch for {path}")
        self.verified_resources.add(path)
        if path.startswith("archive/"):
            self.archive_paths.append(path)
            self.verified_archive_paths.add(path)
            self.archive_sizes[path] = data_len
            self.archive_methods[path] = method
            if method != 0:
                self.verified_deflate_archives[path] = data_len
        elif path.startswith("indexes/"):
            self.index_paths.append(path)
            lower = path.lower()
            rem = self.max_index_bytes - self.cumulative_index_bytes
            if rem < 0:
                return self._fail("cumulative uncompressed WACZ index bytes exceed limit")
            idx_raw = None
            if lower.endswith(".cdx") or lower.endswith(".cdxj"):
                if data_len > rem:
                    return self._fail("cumulative uncompressed WACZ index bytes exceed limit")
                self.cumulative_index_bytes += data_len
                idx_raw = data_len
            elif lower.endswith(".cdx.gz") or lower.endswith(".cdxj.gz"):
                if not decompress_ok:
                    return self._fail(f"failed decompressing WACZ index {path}")
                plain_len = data_len if decompressed_len is None else decompressed_len
                if plain_len > rem:
                    return self._fail("cumulative uncompressed WACZ index bytes exceed limit")
                self.cumulative_index_bytes += plain_len
                idx_raw = plain_len
            else:
                if data_len > rem:
                    return self._fail("cumulative uncompressed WACZ index bytes exceed limit")
                self.cumulative_index_bytes += data_len
                idx_raw = None
            if idx_raw is not None:
                if index_text is None:
                    return self._fail(f"WACZ index {path} is not valid UTF-8")
                self.index_texts.append(index_text)
                if not self.cdxj_text:
                    self.cdxj_text = index_text
        elif path == "pages/pages.jsonl":
            self.has_pages_jsonl = True
            self.pages_jsonl = pages_text or ""
            line_no = 0
            page_count = 0
            for raw_line in self.pages_jsonl.split("\n"):
                line = raw_line.strip()
                if not line:
                    continue
                try:
                    jo = json.loads(line)
                except Exception:
                    return self._fail(f"invalid JSON in pages/pages.jsonl line {line_no}")
                if not isinstance(jo, dict):
                    return self._fail(f"pages/pages.jsonl line {line_no} must be a JSON object")
                if line_no == 0:
                    if jo.get("format") != "json-pages-1.0":
                        return self._fail("pages/pages.jsonl header missing format=json-pages-1.0")
                else:
                    url = jo.get("url")
                    ts = jo.get("ts")
                    if not (isinstance(url, str) and url.strip()):
                        return self._fail(f"pages/pages.jsonl entry missing url at line {line_no}")
                    if not (isinstance(ts, str) and ts.strip()):
                        return self._fail(f"pages/pages.jsonl entry missing ts at line {line_no}")
                    if "title" in jo and not isinstance(jo["title"], str):
                        return self._fail(f"pages/pages.jsonl title must be a string at line {line_no}")
                    page_count += 1
                line_no += 1
            if line_no == 0:
                return self._fail("pages/pages.jsonl must contain header line")
            self.page_count = page_count
        return True

    def add_zip_entry(self, name: str, method: int, comp_size: int, uncomp_size: int) -> bool:
        self.zip_entries.append((name, method, comp_size, uncomp_size))
        if name in self.accounted:
            return True
        is_empty_dir = (
            name.endswith("/") and method == 0 and comp_size == 0 and uncomp_size == 0
        )
        if not is_empty_dir:
            return self._fail(f"unlisted file in WACZ ZIP: {name}")
        return True

    def finalize(self) -> bool:
        for name, method, comp_size, uncomp_size in self.zip_entries:
            if name in self.accounted:
                continue
            is_empty_dir = (
                name.endswith("/") and method == 0 and comp_size == 0 and uncomp_size == 0
            )
            if not is_empty_dir:
                return self._fail(f"unlisted file in WACZ ZIP: {name}")
        if not self.archive_paths:
            return self._fail("WACZ datapackage has no archive/ resources")
        if not self.index_paths or not self.index_texts:
            return self._fail("WACZ datapackage has no valid CDX/CDXJ index resources")
        if not self.has_pages_jsonl:
            return self._fail("WACZ datapackage missing required pages/pages.jsonl resource")
        return True

    def add_cdxj_line(
        self,
        *,
        comment: bool = False,
        empty: bool = False,
        surt: str = "a",
        ts: str = "20200101000000",
        url: str = "http://a",
        status=200,
        filename: str = "a.warc.gz",
        offset: int = 0,
        length: int = 10,
        json_ok: bool = True,
        gz_magic: bool = True,
        gzip_ok: bool = True,
        consumed_all: bool = True,
        warc_magic: bool = True,
        warc_parse_ok: bool = True,
    ) -> bool:
        if empty or comment:
            return True
        if not json_ok:
            return self._fail("invalid JSON payload in WACZ CDXJ line")
        if not surt:
            return self._fail("malformed CDXJ line in WACZ index")
        if not ts or ts.startswith("{"):
            return self._fail("malformed CDXJ line in WACZ index")
        if not (isinstance(url, str) and url.strip()):
            return self._fail("CDXJ line missing url")
        if not cdxj_status_valid(status):
            return self._fail("CDXJ line has invalid status field")
        if not filename:
            return self._fail("CDXJ line missing filename")
        if not is_safe_bare_filename(filename):
            return self._fail("CDXJ filename must be a safe bare basename")
        target = "archive/" + filename
        if target not in self.verified_archive_paths:
            return self._fail(f"CDXJ filename references unverified archive: {target}")
        if target not in self.archive_sizes:
            return self._fail(f"CDXJ filename references missing archive entry: {target}")
        if offset < 0 or length <= 0:
            return self._fail("CDXJ range offset/length must satisfy offset >= 0 and length > 0")
        method = self.archive_methods[target]
        size = self.archive_sizes[target]
        if method == 0:
            if offset > size or length > size - offset:
                return self._fail(f"WACZ Range read failed for {target}")
        else:
            full_len = self.verified_deflate_archives.get(target)
            if full_len is None:
                return self._fail(f"missing extracted buffer for deflated archive {target}")
            if offset > full_len or length > full_len - offset:
                return self._fail(f"WACZ CDXJ range out of bounds for deflated archive {target}")
        slice_key = f"{target}:{offset}:{length}"
        if slice_key in self.verified_slices:
            self.range_verified_records += 1
        else:
            is_gz_path = target.lower().endswith(".gz")
            if is_gz_path and not gz_magic:
                return self._fail(f"WACZ Range slice for .gz archive lacks gzip magic: {target}")
            if gz_magic:
                if not gzip_ok:
                    return self._fail(f"WACZ Range gzip slice failed decompression: {target}")
                if not consumed_all:
                    return self._fail(f"WACZ Range gzip slice contains trailing bytes: {target}")
                if not warc_magic:
                    return self._fail(f"WACZ Range decompressed slice does not begin with WARC/: {target}")
                if not warc_parse_ok:
                    return self._fail(f"WACZ Range slice is not a valid WARC record: {target}")
            else:
                if not warc_magic:
                    return self._fail(f"WACZ Range slice for plain WARC does not begin with WARC/: {target}")
                if not warc_parse_ok:
                    return self._fail(f"WACZ Range slice is not a valid WARC record: {target}")
            self.verified_slices.add(slice_key)
            self.range_verified_records += 1
        self.cdxj_entry_count += 1
        self.cdxj_refs.append({
            "target": target, "offset": offset, "length": length,
            "method": method, "size": size, "slice_key": slice_key,
        })
        return True

    def check_invariants(self, chk: Checker) -> None:
        # W1/W9: no unlisted non-directory ZIP entry.
        for name, method, comp_size, uncomp_size in self.zip_entries:
            is_empty_dir = (
                name.endswith("/") and method == 0 and comp_size == 0 and uncomp_size == 0
            )
            chk.check(
                name in self.accounted or is_empty_dir,
                f"W1 unlisted ZIP entry accepted: {name}",
            )
        # W2: accounting set and resource path safety/uniqueness.
        chk.eq(
            self.accounted,
            {"datapackage.json", "datapackage-digest.json"} | set(self.resource_paths),
            "W2 accounted set",
        )
        chk.eq(len(self.resource_paths), len(set(self.resource_paths)), "W2 unique resource paths")
        for p in self.resource_paths:
            chk.check(is_safe_wacz_resource_path(p), f"W2 unsafe resource path accepted: {p!r}")
            chk.check(p not in ("datapackage.json", "datapackage-digest.json"), "W2 manifest listed as resource")
        # W3: mandatory resources.
        chk.check(bool(self.archive_paths), "W3 no archive/ resources")
        chk.check(bool(self.index_paths) and bool(self.index_texts), "W3 no decoded index resources")
        chk.check(self.has_pages_jsonl, "W3 missing pages/pages.jsonl")
        # W4: cumulative index bytes.
        chk.check(
            self.cumulative_index_bytes <= self.max_index_bytes,
            f"W4 cumulative index bytes {self.cumulative_index_bytes} > {self.max_index_bytes}",
        )
        # W5: every resource verified; archive bookkeeping consistent.
        for p in self.resource_paths:
            chk.check(p in self.verified_resources, f"W5 unverified resource accepted: {p}")
        for p in self.archive_paths:
            chk.check(p in self.verified_archive_paths, f"W5 archive not verified: {p}")
            chk.check(p in self.archive_sizes, f"W5 archive size missing: {p}")
        for p in self.verified_deflate_archives:
            chk.check(p in self.verified_archive_paths, f"W5 deflate archive not verified: {p}")
            chk.check(self.archive_methods[p] != 0, f"W5 STORE archive in deflate map: {p}")
        # W6/W7/W10: CDXJ references and slice cache.
        chk.check(
            self.range_verified_records <= self.cdxj_entry_count,
            "W7 range_verified_records exceeds cdxj_entry_count",
        )
        chk.check(
            len(self.verified_slices) <= self.range_verified_records,
            "W7 cached slices exceed verified records",
        )
        for ref in self.cdxj_refs:
            target = ref["target"]
            chk.check(target in self.verified_archive_paths, f"W6 unverified archive referenced: {target}")
            chk.check(is_safe_bare_filename(target[len("archive/"):]), "W6 unsafe bare filename")
            chk.check(ref["offset"] >= 0 and ref["length"] > 0, "W6 invalid offset/length")
            chk.check(
                ref["offset"] + ref["length"] <= ref["size"],
                f"W6/W10 range exceeds archive size for {target}",
            )
            chk.check(ref["slice_key"] in self.verified_slices, "W6 slice not validated")
        # W8: pages.jsonl structure.
        if self.has_pages_jsonl:
            lines = [ln.strip() for ln in self.pages_jsonl.split("\n") if ln.strip()]
            chk.check(bool(lines), "W8 pages.jsonl has no header line")
            if lines:
                header = json.loads(lines[0])
                chk.eq(header.get("format"), "json-pages-1.0", "W8 pages header format")
                for ln in lines[1:]:
                    entry = json.loads(ln)
                    chk.check(isinstance(entry.get("url"), str) and entry["url"].strip(), "W8 page url")
                    chk.check(isinstance(entry.get("ts"), str) and entry["ts"].strip(), "W8 page ts")
                chk.eq(self.page_count, len(lines) - 1, "W8 page_count")


def check_path_predicates(chk: Checker) -> None:
    alphabet = ["a", "A", "1", ".", "/", "\\", ":", "\x00", "\x1f", "\x7f", "\x80", "\x9f", " "]
    strings = [""]
    for length in range(1, 5):
        cur = [""]
        for _ in range(length):
            cur = [s + c for s in cur for c in alphabet]
        strings.extend(cur)
    for s in strings:
        chk.case()
        chk.eq(is_safe_wacz_resource_path(s), ref_safe_resource_path(s), f"resource path predicate {s!r}")
        chk.eq(is_safe_bare_filename(s), ref_safe_bare_filename(s), f"bare filename predicate {s!r}")
    for p in (
        "archive/a.warc.gz", "indexes/a.cdxj", "pages/pages.jsonl", "a/b/c",
        "../x", "a/../b", "a//b", "/a", "a/", "C:foo", "c:foo", "1:foo",
        "a\\b", "a\x00b", "a\x7fb", "a\x80b", "a\x9fb", ".", "..", "a/./b",
    ):
        chk.case()
        chk.eq(is_safe_wacz_resource_path(p), ref_safe_resource_path(p), f"resource path {p!r}")
    for f in ("a.warc.gz", "a.warc", ".", "..", "", "a/b", "a\\b", "a\x00b", "a\x7fb", "a\x80b", "a\x9fb"):
        chk.case()
        chk.eq(is_safe_bare_filename(f), ref_safe_bare_filename(f), f"bare filename {f!r}")


def check_scalar_helpers(chk: Checker) -> None:
    # cdxj_status_valid.
    for v in (None, 0, 1, 200, I32_MAX, I32_MAX + 1, -1, 1.5, 0.0, 200.0,
              float("nan"), float("inf"), "0", "200", str(I32_MAX),
              str(I32_MAX + 1), "-1", "", "abc", True, False, [], {}):
        chk.case()
        want = (
            v is None
            or (isinstance(v, int) and not isinstance(v, bool) and 0 <= v <= I32_MAX)
            or (isinstance(v, float) and v == v and v not in (float("inf"), float("-inf"))
                and 0 <= v <= I32_MAX and v == int(v))
            or (isinstance(v, str) and v.isascii() and v.isdigit()
                and 0 <= int(v) <= I32_MAX)
        )
        chk.eq(cdxj_status_valid(v), want, f"cdxj_status_valid({v!r})")
    # parse_decimal_i64 exhaustive over short digit strings + boundaries.
    for length in range(0, 5):
        for n in range(10 ** length):
            s = f"{n:0{length}d}" if length else ""
            chk.case()
            chk.eq(parse_decimal_i64(s), int(s) if s else None, f"parse_decimal_i64({s!r})")
    for s, want in (
        ("9223372036854775807", I64_MAX),
        ("9223372036854775808", None),
        ("09223372036854775807", I64_MAX),
        ("0000000000000000000000", 0),
        (" 42 ", 42),
        ("+42", None),
        ("-1", None),
        ("1a", None),
        ("", None),
    ):
        chk.case()
        chk.eq(parse_decimal_i64(s), want, f"parse_decimal_i64({s!r})")
    # wacz_hash_matches.
    data = b"hello wacz"
    sha = hashlib.sha256(data).hexdigest()
    md5 = hashlib.md5(data).hexdigest()
    for declared, want in (
        (f"sha256:{sha}", True),
        (f"SHA256:{sha.upper()}", True),
        (f" sha256:{sha} ", True),
        (f"md5:{md5}", True),
        (f"MD5:{md5.upper()}", True),
        (f"sha256:{'0' * 64}", False),
        (f"md5:{'0' * 32}", False),
        ("sha1:" + "0" * 40, False),
        ("sha256", False),
        ("", False),
    ):
        chk.case()
        chk.eq(wacz_hash_matches(declared, data), want, f"wacz_hash_matches({declared!r})")


VALID_PAGES = '{"format":"json-pages-1.0","pages":[]}\n{"url":"http://a","ts":"2020-01-01T00:00:00Z"}\n'
VALID_CDXJ = 'a 20200101000000 {"url":"http://a","filename":"a.warc.gz","offset":0,"length":10}\n'


def resource_event(kind: str, limit: int):
    """Returns kwargs for WaczModel.add_resource or None for invalid path."""
    if kind == "archive_gz":
        return dict(path="archive/a.warc.gz", data_len=100, declared_bytes=100,
                    hash_ok=True, method=8)
    if kind == "archive_store":
        return dict(path="archive/b.warc", data_len=50, declared_bytes=50,
                    hash_ok=True, method=0)
    if kind == "index_cdxj":
        return dict(path="indexes/a.cdxj", data_len=20, declared_bytes=20,
                    hash_ok=True, index_text=VALID_CDXJ)
    if kind == "index_gz":
        return dict(path="indexes/a.cdxj.gz", data_len=10, declared_bytes=10,
                    hash_ok=True, decompressed_len=20, index_text=VALID_CDXJ)
    if kind == "index_other":
        return dict(path="indexes/other.txt", data_len=5, declared_bytes=5,
                    hash_ok=True, index_text=None)
    if kind == "pages":
        return dict(path="pages/pages.jsonl", data_len=len(VALID_PAGES),
                    declared_bytes=len(VALID_PAGES), hash_ok=True, pages_text=VALID_PAGES)
    if kind == "other":
        return dict(path="other.txt", data_len=3, declared_bytes=3, hash_ok=True)
    if kind == "dup_archive":
        return dict(path="archive/a.warc.gz", data_len=100, declared_bytes=100,
                    hash_ok=True, method=8)
    if kind == "unsafe_path":
        return dict(path="../evil", data_len=1, declared_bytes=1, hash_ok=True)
    if kind == "manifest_as_resource":
        return dict(path="datapackage.json", data_len=1, declared_bytes=1, hash_ok=True)
    if kind == "bad_hash":
        return dict(path="archive/c.warc.gz", data_len=10, declared_bytes=10,
                    hash_ok=False, method=8)
    if kind == "bad_bytes":
        return dict(path="archive/d.warc.gz", data_len=10, declared_bytes=11,
                    hash_ok=True, method=8)
    if kind == "extract_fail":
        return dict(path="archive/e.warc.gz", data_len=10, declared_bytes=10,
                    hash_ok=True, extract_ok=False, method=8)
    if kind == "bad_pages_header":
        return dict(path="pages/pages.jsonl", data_len=10, declared_bytes=10,
                    hash_ok=True, pages_text='{"format":"wrong"}\n')
    if kind == "bad_pages_entry":
        return dict(path="pages/pages.jsonl", data_len=10, declared_bytes=10,
                    hash_ok=True, pages_text='{"format":"json-pages-1.0"}\n{"url":"http://a"}\n')
    if kind == "bad_index_utf8":
        return dict(path="indexes/a.cdxj", data_len=20, declared_bytes=20,
                    hash_ok=True, index_text=None)
    if kind == "bad_gz_index":
        return dict(path="indexes/a.cdxj.gz", data_len=10, declared_bytes=10,
                    hash_ok=True, decompress_ok=False, index_text=VALID_CDXJ)
    if kind == "big_index":
        return dict(path="indexes/big.cdxj", data_len=50, declared_bytes=50,
                    hash_ok=True, index_text=VALID_CDXJ)
    if kind == "huge_index":
        return dict(path="indexes/huge.cdxj", data_len=MAX_INDEX_BYTES,
                    declared_bytes=MAX_INDEX_BYTES, hash_ok=True, index_text=VALID_CDXJ)
    if kind == "small_index":
        return dict(path="indexes/small.cdxj", data_len=1, declared_bytes=1,
                    hash_ok=True, index_text=VALID_CDXJ)
    raise ValueError(kind)


def replay(resource_kinds: list[str], zip_events: list[tuple], cdxj_events: list[dict],
           limit: int = MAX_INDEX_BYTES):
    m = WaczModel(max_index_bytes=limit)
    for kind in resource_kinds:
        if not m.add_resource(**resource_event(kind, limit)):
            return False, m
    for name, method, comp, uncomp in zip_events:
        if not m.add_zip_entry(name, method, comp, uncomp):
            return False, m
    if not m.finalize():
        return False, m
    for ev in cdxj_events:
        if not m.add_cdxj_line(**ev):
            return False, m
    return True, m


def check_resource_sequences(chk: Checker) -> None:
    # Exhaustive sequences up to length 3 over a reduced event set.
    events = [
        "archive_gz", "index_cdxj", "pages", "other",
        "dup_archive", "unsafe_path", "bad_hash", "bad_bytes",
    ]
    limit = 50
    accepted = 0
    for length in range(0, 4):
        def rec(prefix: list[str]):
            nonlocal accepted
            if len(prefix) == length:
                ok, m = replay(prefix, [], [], limit=limit)
                chk.case()
                if ok:
                    accepted += 1
                    m.check_invariants(chk)
                return
            for ev in events:
                prefix.append(ev)
                rec(prefix)
                prefix.pop()
        rec([])
    chk.check(accepted > 0, "resource sequence search found no accepted state")
    # Cumulative index byte limit: 50-byte limit, 49 + 1 ok, 50 + 1 fails.
    base = ["archive_gz", "pages"]
    ok, m = replay(base + ["big_index"], [], [], limit=50)
    chk.check(ok, "index exactly at limit should be accepted")
    m.check_invariants(chk)
    ok, m = replay(base + ["big_index", "small_index"], [], [], limit=50)
    chk.check(not ok, "index over cumulative limit must be rejected")
    ok, m = replay(base + ["small_index", "big_index"], [], [], limit=51)
    chk.check(ok, "1 + 50 == limit should be accepted")
    m.check_invariants(chk)
    ok, m = replay(base + ["small_index", "small_index"], [], [], limit=50)
    chk.check(not ok, "duplicate index path must be rejected")
    # Real 128 MiB limit boundary.
    ok, m = replay(base + ["huge_index"], [], [], limit=MAX_INDEX_BYTES)
    chk.check(ok, "128 MiB index at limit should be accepted")
    m.check_invariants(chk)
    ok, m = replay(base + ["huge_index", "small_index"], [], [], limit=MAX_INDEX_BYTES)
    chk.check(not ok, "128 MiB + 1 index must be rejected")
    # Mandatory resources: missing archive/index/pages must fail finalize.
    for kinds in ([], ["index_cdxj", "pages"], ["archive_gz", "pages"], ["archive_gz", "index_cdxj"]):
        ok, _ = replay(kinds, [], [], limit=limit)
        chk.case()
        chk.check(not ok, f"finalize accepted missing mandatory resources: {kinds}")
    # Targeted resource validation failures and accepted variants.
    for kinds in (
        ["archive_gz", "index_cdxj", "bad_pages_header"],
        ["archive_gz", "index_cdxj", "bad_pages_entry"],
        ["archive_gz", "pages", "bad_index_utf8"],
        ["archive_gz", "pages", "bad_gz_index"],
        ["archive_gz", "pages", "manifest_as_resource"],
        ["archive_gz", "pages", "extract_fail"],
        ["archive_gz", "pages", "index_other"],
    ):
        ok, _ = replay(kinds, [], [], limit=limit)
        chk.case()
        chk.check(not ok, f"invalid resource sequence accepted: {kinds}")
    for kinds in (
        ["archive_gz", "pages", "index_gz"],
        ["archive_store", "index_cdxj", "pages"],
    ):
        ok, m = replay(kinds, [], [], limit=limit)
        chk.case()
        chk.check(ok, f"valid resource sequence rejected: {kinds}")
        if ok:
            m.check_invariants(chk)


def check_zip_sequences(chk: Checker) -> None:
    base_resources = ["archive_gz", "index_cdxj", "pages"]
    zip_events = [
        ("archive/a.warc.gz", 8, 100, 100),
        ("indexes/a.cdxj", 0, 20, 20),
        ("pages/pages.jsonl", 0, len(VALID_PAGES), len(VALID_PAGES)),
        ("unlisted.txt", 0, 5, 5),
        ("emptydir/", 0, 0, 0),
        ("emptydir/", 8, 0, 0),
        ("emptydir/", 0, 1, 1),
        ("datapackage.json", 0, 10, 10),
    ]
    accepted = 0
    for length in range(0, 4):
        def rec(prefix: list[tuple]):
            nonlocal accepted
            if len(prefix) == length:
                ok, m = replay(base_resources, prefix, [])
                chk.case()
                if ok:
                    accepted += 1
                    m.check_invariants(chk)
                return
            for ev in zip_events:
                prefix.append(ev)
                rec(prefix)
                prefix.pop()
        rec([])
    chk.check(accepted > 0, "zip sequence search found no accepted state")


def cdxj_event(kind: str) -> dict:
    good_gz = dict(filename="a.warc.gz", offset=0, length=10, gz_magic=True,
                   gzip_ok=True, consumed_all=True, warc_magic=True, warc_parse_ok=True)
    good_plain = dict(filename="b.warc", offset=0, length=10, gz_magic=False,
                      warc_magic=True, warc_parse_ok=True)
    if kind == "good_gz":
        return good_gz
    if kind == "good_plain":
        return good_plain
    if kind == "good_gz_edge":
        return dict(good_gz, offset=90, length=10)
    if kind == "good_plain_edge":
        return dict(good_plain, offset=40, length=10)
    if kind == "dup_bad_gzip":
        # Same slice key as good_gz but flags would fail if revalidated.
        return dict(good_gz, gzip_ok=False, warc_parse_ok=False)
    if kind == "missing_archive":
        return dict(good_gz, filename="missing.warc.gz")
    if kind == "unsafe_filename":
        return dict(good_gz, filename="../a.warc.gz")
    if kind == "neg_offset":
        return dict(good_gz, offset=-1)
    if kind == "zero_length":
        return dict(good_gz, length=0)
    if kind == "oob_gz":
        return dict(good_gz, offset=95, length=10)
    if kind == "oob_plain":
        return dict(good_plain, offset=45, length=10)
    if kind == "gz_no_magic":
        return dict(good_gz, gz_magic=False)
    if kind == "gzip_fail":
        return dict(good_gz, gzip_ok=False)
    if kind == "gzip_trailing":
        return dict(good_gz, consumed_all=False)
    if kind == "no_warc_magic":
        return dict(good_gz, warc_magic=False)
    if kind == "warc_parse_fail":
        return dict(good_gz, warc_parse_ok=False)
    if kind == "plain_no_magic":
        return dict(good_plain, warc_magic=False)
    if kind == "bad_status":
        return dict(good_gz, status=-1)
    if kind == "missing_url":
        return dict(good_gz, url="")
    if kind == "comment":
        return dict(comment=True)
    if kind == "empty":
        return dict(empty=True)
    raise ValueError(kind)


def check_cdxj_sequences(chk: Checker) -> None:
    base_resources = ["archive_gz", "archive_store", "index_cdxj", "pages"]
    events = [
        "good_gz", "good_plain", "good_gz_edge", "good_plain_edge",
        "dup_bad_gzip", "missing_archive", "unsafe_filename", "neg_offset",
        "zero_length", "oob_gz", "oob_plain", "gz_no_magic", "gzip_fail",
        "gzip_trailing", "no_warc_magic", "warc_parse_fail", "plain_no_magic",
        "bad_status", "missing_url", "comment", "empty",
    ]
    accepted = 0
    for length in range(0, 4):
        def rec(prefix: list[str]):
            nonlocal accepted
            if len(prefix) == length:
                ok, m = replay(base_resources, [], [cdxj_event(k) for k in prefix])
                chk.case()
                if ok:
                    accepted += 1
                    m.check_invariants(chk)
                return
            for ev in events:
                prefix.append(ev)
                rec(prefix)
                prefix.pop()
        rec([])
    chk.check(accepted > 0, "cdxj sequence search found no accepted state")
    # Duplicate slice caching: first good_gz validates; second with bad flags is
    # accepted without revalidation and increments range_verified_records.
    ok, m = replay(base_resources, [], [cdxj_event("good_gz"), cdxj_event("dup_bad_gzip")])
    chk.check(ok, "cached duplicate slice should be accepted")
    m.check_invariants(chk)
    chk.eq(m.cdxj_entry_count, 2, "duplicate line counted")
    chk.eq(m.range_verified_records, 2, "duplicate line counted as verified")
    chk.eq(len(m.verified_slices), 1, "duplicate slice cached once")
    # A bad slice first must be rejected (no cache to hide behind).
    ok, _ = replay(base_resources, [], [cdxj_event("dup_bad_gzip")])
    chk.check(not ok, "unvalidated bad slice must be rejected")
    # Comment/empty lines are skipped and not counted.
    ok, m = replay(base_resources, [], [cdxj_event("comment"), cdxj_event("empty"), cdxj_event("good_gz")])
    chk.check(ok, "comment/empty lines should be skipped")
    chk.eq(m.cdxj_entry_count, 1, "comment/empty lines not counted")
    m.check_invariants(chk)


def check_combined(chk: Checker) -> None:
    res_events = ["archive_gz", "archive_store", "index_cdxj", "pages", "bad_hash"]
    zip_events = [
        ("archive/a.warc.gz", 8, 100, 100),
        ("unlisted.txt", 0, 5, 5),
        ("emptydir/", 0, 0, 0),
        ("pages/pages.jsonl", 0, len(VALID_PAGES), len(VALID_PAGES)),
    ]
    cdxj_events = ["good_gz", "good_plain", "oob_gz", "gz_no_magic", "comment", "bad_status"]
    accepted = 0
    for r1 in res_events:
        for r2 in res_events:
            for r3 in res_events:
                for z1 in zip_events:
                    for z2 in zip_events:
                        for c1 in cdxj_events:
                            for c2 in cdxj_events:
                                ok, m = replay(
                                    [r1, r2, r3], [z1, z2],
                                    [cdxj_event(c1), cdxj_event(c2)],
                                )
                                chk.case()
                                if ok:
                                    accepted += 1
                                    m.check_invariants(chk)
    chk.check(accepted > 0, "combined search found no accepted state")


def check_synthetic_wacz(chk: Checker) -> None:
    """Builds a real minimal WACZ and runs the model's checks on its bytes."""
    def make_wacz(extra_entries=(), mutate=None):
        warc = (
            b"WARC/1.1\r\n"
            b"WARC-Type: response\r\n"
            b"WARC-Record-ID: <urn:uuid:00000000-0000-0000-0000-000000000001>\r\n"
            b"WARC-Date: 2020-01-01T00:00:00Z\r\n"
            b"WARC-Target-URI: http://example.com/\r\n"
            b"Content-Type: application/http; msgtype=response\r\n"
            b"Content-Length: 0\r\n\r\n\r\n\r\n"
        )
        gz_warc = gzip.compress(warc, mtime=0)
        cdxj = (
            'com,example)/ 20200101000000 '
            '{"url":"http://example.com/","filename":"a.warc.gz",'
            '"offset":0,"length":%d,"status":"200"}\n' % len(gz_warc)
        ).encode()
        pages = (
            '{"format":"json-pages-1.0","pages":[]}\n'
            '{"url":"http://example.com/","ts":"2020-01-01T00:00:00Z"}\n'
        ).encode()
        resources = [
            {"name": "a.warc.gz", "path": "archive/a.warc.gz", "bytes": len(gz_warc),
             "hash": "sha256:" + hashlib.sha256(gz_warc).hexdigest()},
            {"name": "a.cdxj", "path": "indexes/a.cdxj", "bytes": len(cdxj),
             "hash": "sha256:" + hashlib.sha256(cdxj).hexdigest()},
            {"name": "pages.jsonl", "path": "pages/pages.jsonl", "bytes": len(pages),
             "hash": "sha256:" + hashlib.sha256(pages).hexdigest()},
        ]
        dp = {
            "profile": "data-package",
            "wacz_version": "1.1.1",
            "title": "synthetic",
            "resources": resources,
        }
        if mutate == "bad_resource_hash":
            dp["resources"][0]["hash"] = "sha256:" + "0" * 64
        if mutate == "bad_resource_bytes":
            dp["resources"][0]["bytes"] += 1
        if mutate == "duplicate_resource":
            dp["resources"].append(dict(dp["resources"][0]))
        if mutate == "unsafe_path":
            dp["resources"].append({"name": "x", "path": "../x", "bytes": 1,
                                    "hash": "sha256:" + hashlib.sha256(b"x").hexdigest()})
        if mutate == "manifest_as_resource":
            dp["resources"].append({"name": "dp", "path": "datapackage.json", "bytes": 1,
                                    "hash": "sha256:" + hashlib.sha256(b"x").hexdigest()})
        if mutate == "missing_pages":
            dp["resources"] = [r for r in dp["resources"] if r["path"] != "pages/pages.jsonl"]
        if mutate == "missing_archive":
            dp["resources"] = [r for r in dp["resources"] if not r["path"].startswith("archive/")]
        if mutate == "missing_index":
            dp["resources"] = [r for r in dp["resources"] if not r["path"].startswith("indexes/")]
        dp_bytes = json.dumps(dp, separators=(",", ":")).encode()
        dd = {"path": "datapackage.json",
              "hash": "sha256:" + hashlib.sha256(dp_bytes).hexdigest()}
        if mutate == "bad_dp_digest":
            dd["hash"] = "sha256:" + "0" * 64
        dd_bytes = json.dumps(dd, separators=(",", ":")).encode()
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w", zipfile.ZIP_STORED) as zf:
            zf.writestr("datapackage.json", dp_bytes)
            zf.writestr("datapackage-digest.json", dd_bytes)
            zf.writestr("archive/a.warc.gz", gz_warc)
            zf.writestr("indexes/a.cdxj", cdxj)
            zf.writestr("pages/pages.jsonl", pages)
            for name, data in extra_entries:
                zf.writestr(name, data)
        return buf.getvalue()

    def verify_model(raw: bytes) -> tuple[bool, str | None]:
        try:
            zf = zipfile.ZipFile(io.BytesIO(raw))
        except Exception as exc:
            return False, f"invalid ZIP: {exc}"
        names = zf.namelist()
        if "datapackage.json" not in names or "datapackage-digest.json" not in names:
            return False, "missing manifest"
        dp_bytes = zf.read("datapackage.json")
        dd_bytes = zf.read("datapackage-digest.json")
        try:
            dd = json.loads(dd_bytes)
            dp = json.loads(dp_bytes)
        except Exception:
            return False, "invalid JSON"
        if dd.get("path") != "datapackage.json":
            return False, "bad digest path"
        if not wacz_hash_matches(dd.get("hash", ""), dp_bytes):
            return False, "bad datapackage digest"
        if dp.get("profile") != "data-package":
            return False, "bad profile"
        if not isinstance(dp.get("wacz_version"), str) or not dp["wacz_version"].strip():
            return False, "missing wacz_version"
        resources = dp.get("resources")
        if not isinstance(resources, list) or not resources:
            return False, "missing resources"
        m = WaczModel()
        for r in resources:
            if not isinstance(r, dict):
                return False, "resource not object"
            name = r.get("name")
            path = r.get("path")
            if not isinstance(name, str) or not name.strip():
                return False, "missing name"
            if not isinstance(path, str) or not path:
                return False, "missing path"
            if path not in names:
                return False, f"missing entry {path}"
            data = zf.read(path)
            info = zf.getinfo(path)
            ok = m.add_resource(
                path,
                data_len=len(data),
                declared_bytes=r.get("bytes") if isinstance(r.get("bytes"), int) else -1,
                hash_ok=wacz_hash_matches(r.get("hash", ""), data),
                extract_ok=True,
                method=0 if info.compress_type == zipfile.ZIP_STORED else 8,
                index_text=data.decode("utf-8") if path.startswith("indexes/") and path.lower().endswith((".cdx", ".cdxj")) else None,
                pages_text=data.decode("utf-8") if path == "pages/pages.jsonl" else None,
            )
            if not ok:
                return False, m.error
        for info in zf.infolist():
            if not m.add_zip_entry(info.filename, 0 if info.compress_type == zipfile.ZIP_STORED else 8,
                                   info.compress_size, info.file_size):
                return False, m.error
        if not m.finalize():
            return False, m.error
        for text in m.index_texts:
            for raw_line in text.split("\n"):
                line = raw_line.strip()
                if not line or line.startswith("!"):
                    continue
                parts = line.split(" ", 2)
                if len(parts) < 3:
                    return False, "malformed CDXJ"
                surt, ts, js = parts
                try:
                    co = json.loads(js)
                except Exception:
                    return False, "bad CDXJ JSON"
                fname = co.get("filename", "")
                target = "archive/" + fname
                if target not in m.verified_archive_paths:
                    return False, "CDXJ target unverified"
                off = co.get("offset")
                length = co.get("length")
                if not isinstance(off, int) or not isinstance(length, int):
                    return False, "bad offset/length"
                if off < 0 or length <= 0 or off + length > m.archive_sizes[target]:
                    return False, "CDXJ range out of bounds"
                data = zf.read(target)
                slice_bytes = data[off:off + length]
                gz_magic = len(slice_bytes) >= 2 and slice_bytes[0] == 0x1F and slice_bytes[1] == 0x8B
                gzip_ok = consumed_all = warc_magic = warc_parse_ok = True
                if gz_magic:
                    try:
                        dec = zlib.decompressobj(16 + 15)
                        plain = dec.decompress(slice_bytes) + dec.flush()
                        gzip_ok = dec.eof
                        consumed_all = dec.eof and len(dec.unused_data) == 0
                        warc_magic = plain.startswith(b"WARC/")
                        warc_parse_ok = b"WARC/1." in plain[:16] and b"Content-Length:" in plain
                    except Exception:
                        gzip_ok = consumed_all = warc_magic = warc_parse_ok = False
                else:
                    warc_magic = slice_bytes.startswith(b"WARC/")
                    warc_parse_ok = b"WARC/1." in slice_bytes[:16] and b"Content-Length:" in slice_bytes
                if not m.add_cdxj_line(
                    surt=surt, ts=ts, url=co.get("url", ""), status=co.get("status"),
                    filename=fname, offset=off, length=length,
                    gz_magic=gz_magic, gzip_ok=gzip_ok, consumed_all=consumed_all,
                    warc_magic=warc_magic, warc_parse_ok=warc_parse_ok,
                ):
                    return False, m.error
        m.check_invariants(chk)
        return True, None

    ok, err = verify_model(make_wacz())
    chk.case()
    chk.check(ok, f"synthetic valid WACZ rejected: {err}")
    for mutate in (
        "bad_resource_hash", "bad_resource_bytes", "duplicate_resource",
        "unsafe_path", "manifest_as_resource", "missing_pages",
        "missing_archive", "missing_index", "bad_dp_digest",
    ):
        ok, err = verify_model(make_wacz(mutate=mutate))
        chk.case()
        chk.check(not ok, f"synthetic WACZ mutation {mutate} was accepted")
    ok, err = verify_model(make_wacz(extra_entries=[("smuggled.txt", b"evil")]))
    chk.case()
    chk.check(not ok, "unlisted ZIP entry smuggling was accepted")


def check_all(chk: Checker) -> None:
    check_path_predicates(chk)
    check_scalar_helpers(chk)
    check_resource_sequences(chk)
    check_zip_sequences(chk)
    check_cdxj_sequences(chk)
    check_combined(chk)
    check_synthetic_wacz(chk)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--search", action="store_true", help="run bounded search (same as default)")
    parser.parse_args()
    chk = Checker("wacz")
    check_all(chk)
    chk.done()


if __name__ == "__main__":
    run_main(main)
