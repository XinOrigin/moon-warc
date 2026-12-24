"""Executable model of corpus/corpus.mbt, corpus/dedup.mbt, corpus/filters.mbt,
corpus/html.mbt, and pipeline/filter.mbt.

Covers:
  C1  CorpusPipeline stats accounting and kept-document invariants
  C2  CorpusConfig sanitization bounds
  C3  SimHash 4-band pigeonhole completeness and index behavior
  C4  MinHash select_lsh_bands / MinHashLshIndex invariants and explicit-band counterexample
  C5  ArchiveFilter predicate semantics and 17-digit timestamp rejection
  C6  apply_quality_profile ordering and reason prefixes
  C7  align_utf8_cut valid UTF-8 boundary and html/export drift
  C8  decode_numeric_entity scalar / surrogate / control / Win1252 mapping
  C9  detect_script_language classification invariants
"""

from __future__ import annotations

import itertools
import math
from pathlib import Path

from checklib import Checker, run_model

ROOT = Path(__file__).resolve().parents[3]


# ---------------------------------------------------------------------------
# C1: CorpusPipeline stats accounting
# ---------------------------------------------------------------------------

OUTCOMES = [
    "non_html", "http_status", "too_short", "low_quality",
    "language", "exact_dup", "near_dup", "kept",
]


def model_corpus_feed(outcomes: list[tuple[str, int]]) -> dict:
    stats = {
        "total_records": 0,
        "html_candidates": 0,
        "kept_documents": 0,
        "dropped_non_html": 0,
        "dropped_http_status": 0,
        "dropped_too_short": 0,
        "dropped_low_quality": 0,
        "dropped_language": 0,
        "dropped_exact_dup": 0,
        "dropped_near_dup": 0,
        "total_output_chars": 0,
    }
    docs = []
    for outcome, char_count in outcomes:
        stats["total_records"] += 1
        if outcome == "non_html":
            stats["dropped_non_html"] += 1
        elif outcome == "http_status":
            stats["dropped_http_status"] += 1
        else:
            stats["html_candidates"] += 1
            if outcome == "too_short":
                stats["dropped_too_short"] += 1
            elif outcome == "low_quality":
                stats["dropped_low_quality"] += 1
            elif outcome == "language":
                stats["dropped_language"] += 1
            elif outcome == "exact_dup":
                stats["dropped_exact_dup"] += 1
            elif outcome == "near_dup":
                stats["dropped_near_dup"] += 1
            elif outcome == "kept":
                stats["kept_documents"] += 1
                stats["total_output_chars"] += char_count
                docs.append({"char_count": char_count})
    return {"stats": stats, "documents": docs}


def check_corpus_stats(c: Checker) -> None:
    for n in range(5):
        for combo in itertools.product(OUTCOMES, repeat=n):
            c.case()
            outcomes = [(o, 100 + i) for i, o in enumerate(combo)]
            res = model_corpus_feed(outcomes)
            st = res["stats"]
            docs = res["documents"]
            c.eq(st["total_records"], n, "total_records == feeds")
            c.eq(
                st["total_records"],
                st["kept_documents"] + st["dropped_non_html"] + st["dropped_http_status"]
                + st["dropped_too_short"] + st["dropped_low_quality"] + st["dropped_language"]
                + st["dropped_exact_dup"] + st["dropped_near_dup"],
                "total_records == kept + all drops",
            )
            c.eq(
                st["html_candidates"],
                st["kept_documents"] + st["dropped_too_short"] + st["dropped_low_quality"]
                + st["dropped_language"] + st["dropped_exact_dup"] + st["dropped_near_dup"],
                "html_candidates == kept + post-html drops",
            )
            c.eq(st["kept_documents"], len(docs), "kept == documents.length")
            c.eq(st["total_output_chars"], sum(d["char_count"] for d in docs), "output chars == sum char_count")
            c.check(st["html_candidates"] <= st["total_records"], "html_candidates <= total_records")
            c.check(st["kept_documents"] <= st["html_candidates"], "kept <= html_candidates")
            c.check(all(v >= 0 for v in st.values()), "all counters non-negative")


# ---------------------------------------------------------------------------
# C2: CorpusConfig sanitization
# ---------------------------------------------------------------------------

def sanitize_ratio(v: float, fallback: float) -> float:
    if math.isnan(v):
        return fallback
    if v < 0.0:
        return 0.0
    if v > 1.0:
        return 1.0
    return v


def sanitize_hamming(k: int) -> int:
    if k < 0:
        return 0
    if k > 64:
        return 64
    return k


def sanitize_config(cfg: dict) -> dict:
    min_chars = 0 if cfg["min_chars"] < 0 else cfg["min_chars"]
    max_chars = min_chars if cfg["max_chars"] < min_chars else cfg["max_chars"]
    min_alpha = sanitize_ratio(cfg["min_alpha_ratio"], 0.50)
    max_dup = sanitize_ratio(cfg["max_duplicate_line_ratio"], 0.40)
    min_unique = sanitize_ratio(cfg["min_unique_token_ratio"], 0.25)
    max_scan = 1048576 if cfg["max_html_scan_bytes"] <= 0 else cfg["max_html_scan_bytes"]
    mode = cfg["dedup_mode"]
    if mode[0] == "ExactOnly":
        clean_mode = ("ExactOnly",)
    elif mode[0] == "SimHash":
        clean_mode = ("SimHash", sanitize_hamming(mode[1]))
    elif mode[0] == "MinHash":
        clean_mode = ("MinHash", sanitize_ratio(mode[1], 0.80))
    else:
        clean_mode = ("Hybrid", sanitize_hamming(mode[1]), sanitize_ratio(mode[2], 0.80))
    return {
        "min_chars": min_chars,
        "max_chars": max_chars,
        "min_alpha_ratio": min_alpha,
        "max_duplicate_line_ratio": max_dup,
        "min_unique_token_ratio": min_unique,
        "max_html_scan_bytes": max_scan,
        "dedup_mode": clean_mode,
    }


def check_config_sanitization(c: Checker) -> None:
    ratios = [-1.0, 0.0, 0.5, 1.0, 2.0, float("nan")]
    modes = [
        ("ExactOnly",),
        ("SimHash", -5), ("SimHash", 0), ("SimHash", 3), ("SimHash", 64), ("SimHash", 65),
        ("MinHash", -1.0), ("MinHash", 0.0), ("MinHash", 0.8), ("MinHash", 1.0), ("MinHash", 2.0),
        ("MinHash", float("nan")),
        ("Hybrid", -1, -1.0), ("Hybrid", 65, 2.0), ("Hybrid", 3, 0.8),
    ]
    for min_chars, max_chars, min_alpha, max_dup, min_unique, max_scan, mode in itertools.product(
        [-5, 0, 80], [-1, 80, 500], ratios, ratios, ratios, [-1, 0, 1], modes
    ):
        c.case()
        cfg = {
            "min_chars": min_chars, "max_chars": max_chars,
            "min_alpha_ratio": min_alpha, "max_duplicate_line_ratio": max_dup,
            "min_unique_token_ratio": min_unique, "max_html_scan_bytes": max_scan,
            "dedup_mode": mode,
        }
        clean = sanitize_config(cfg)
        c.check(clean["min_chars"] >= 0, "min_chars >= 0")
        c.check(clean["max_chars"] >= clean["min_chars"], "max_chars >= min_chars")
        for key in ("min_alpha_ratio", "max_duplicate_line_ratio", "min_unique_token_ratio"):
            c.check(0.0 <= clean[key] <= 1.0, f"{key} in [0,1]")
            c.check(not math.isnan(clean[key]), f"{key} not NaN")
        c.check(clean["max_html_scan_bytes"] > 0, "max_html_scan_bytes > 0")
        cm = clean["dedup_mode"]
        if cm[0] == "SimHash":
            c.check(0 <= cm[1] <= 64, "SimHash hamming in [0,64]")
        elif cm[0] == "MinHash":
            c.check(0.0 <= cm[1] <= 1.0, "MinHash threshold in [0,1]")
        elif cm[0] == "Hybrid":
            c.check(0 <= cm[1] <= 64, "Hybrid hamming in [0,64]")
            c.check(0.0 <= cm[2] <= 1.0, "Hybrid threshold in [0,1]")
        else:
            c.eq(cm, ("ExactOnly",), "ExactOnly preserved")


# ---------------------------------------------------------------------------
# C3: SimHash 4-band pigeonhole completeness and index behavior
# ---------------------------------------------------------------------------

def hamming64(a: int, b: int) -> int:
    return (a ^ b).bit_count()


def check_simhash_pigeonhole(c: Checker) -> None:
    # Exhaustive over all difference masks with <= 3 bits set in 64 bits.
    for k in range(4):
        for bits in itertools.combinations(range(64), k):
            c.case()
            mask = 0
            for bit in bits:
                mask |= 1 << bit
            bands_equal = any(((mask >> (b * 16)) & 0xFFFF) == 0 for b in range(4))
            c.eq(bands_equal, True, "<=3 differing bits leaves at least one 16-bit band equal")
    # Tightness: 4 differing bits, one in each band, leaves no equal band.
    mask4 = (1 << 0) | (1 << 16) | (1 << 32) | (1 << 48)
    c.case()
    c.eq(hamming64(mask4, 0), 4, "mask4 hamming 4")
    c.eq(any(((mask4 >> (b * 16)) & 0xFFFF) == 0 for b in range(4)), False, "4 bits across bands leaves no equal band")
    c.counterexample(
        "C3-CE1",
        "4-band 16-bit SimHash LSH has zero false negatives only for max_hamming <= 3; at "
        "max_hamming = 4 a pair differing in one bit per band shares no band key (bound is tight)",
        {"mask": hex(mask4), "hamming": 4, "bands_equal": False},
    )

    # 4-bit fingerprint model (4 bands x 1 bit) exhaustive index behavior.
    def band_key(fp: int, band: int) -> int:
        return (fp >> band) & 1

    def simhash_find(stored: list[int | None], target: int, max_hamming: int) -> int | None:
        if max_hamming <= 3:
            for b in range(4):
                key = band_key(target, b)
                for idx, existing in enumerate(stored):
                    if existing is not None and band_key(existing, b) == key:
                        if hamming64(existing, target) <= max_hamming:
                            return idx
            return None
        for idx, existing in enumerate(stored):
            if existing is not None and hamming64(existing, target) <= max_hamming:
                return idx
        return None

    for max_hamming in range(0, 6):
        for stored in itertools.product([None, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15], repeat=2):
            for target in range(16):
                c.case()
                res = simhash_find(list(stored), target, max_hamming)
                any_close = any(
                    s is not None and hamming64(s, target) <= max_hamming for s in stored
                )
                if res is not None:
                    c.check(stored[res] is not None, "find never returns None slot")
                    c.check(hamming64(stored[res], target) <= max_hamming, "find only returns within max_hamming")
                if max_hamming <= 3:
                    c.eq(res is not None, any_close, "4-band LSH complete for max_hamming <= 3")
                else:
                    c.eq(res is not None, any_close, "exact scan complete for max_hamming > 3")


# ---------------------------------------------------------------------------
# C4: MinHash LSH band selection and index invariants
# ---------------------------------------------------------------------------

def pow_int(base: float, exp: int) -> float:
    res = 1.0
    b = base
    e = exp
    while e > 0:
        if e & 1:
            res *= b
        b *= b
        e >>= 1
    return res


def select_lsh_bands(num_perm: int, threshold: float) -> int:
    if num_perm < 2 or threshold <= 0.25:
        return 0
    if threshold >= 1.0:
        return 1
    max_bands = num_perm // 2
    for b in range(1, max_bands + 1):
        base_r = num_perm // b
        rem = num_perm % b
        p_miss_long = 1.0 - pow_int(threshold, base_r + 1)
        p_miss_short = 1.0 - pow_int(threshold, base_r)
        miss = pow_int(p_miss_long, rem) * pow_int(p_miss_short, b - rem)
        if 1.0 - miss >= 0.995:
            return b
    return 0


def lsh_recall(num_perm: int, threshold: float, bands: int) -> float:
    if bands <= 0:
        return 0.0
    if threshold >= 1.0:
        return 1.0
    base_r = num_perm // bands
    rem = num_perm % bands
    p_miss_long = 1.0 - pow_int(threshold, base_r + 1)
    p_miss_short = 1.0 - pow_int(threshold, base_r)
    miss = pow_int(p_miss_long, rem) * pow_int(p_miss_short, bands - rem)
    return 1.0 - miss


def check_minhash_bands(c: Checker) -> None:
    thresholds = [0.0, 0.1, 0.25, 0.2500001, 0.26, 0.3, 0.5, 0.7, 0.8, 0.9, 0.99, 1.0, 1.1]
    for num_perm in range(0, 66):
        for threshold in thresholds:
            c.case()
            b = select_lsh_bands(num_perm, threshold)
            if num_perm < 2 or threshold <= 0.25:
                c.eq(b, 0, "tiny num_perm or low threshold returns 0")
            elif threshold >= 1.0:
                c.eq(b, 1, "threshold >= 1 returns 1")
            else:
                c.check(0 <= b <= num_perm // 2, "bands in 0..num_perm/2")
                if b > 0:
                    c.check(num_perm // b >= 2, "rows per band >= 2")
                    c.check(lsh_recall(num_perm, threshold, b) >= 0.995 - 1e-12, "selected bands recall >= 0.995")
                else:
                    for cand in range(1, num_perm // 2 + 1):
                        c.check(lsh_recall(num_perm, threshold, cand) < 0.995 - 1e-12,
                                "0 means no r>=2 band config reaches recall target")

    # MinHashLshIndex::new clamping.
    def new_index(threshold: float, num_perm: int, bands: int) -> dict:
        if math.isnan(threshold):
            clean_t = 0.8
        elif threshold < 0.0:
            clean_t = 0.0
        elif threshold > 1.0:
            clean_t = 1.0
        else:
            clean_t = threshold
        p = 64 if num_perm <= 0 else num_perm
        if clean_t <= 0.0:
            b, use_lsh = 0, False
        elif bands > 0:
            max_bands = p // 2
            clamped = max_bands if bands > max_bands else bands
            if clamped <= 0:
                b, use_lsh = 0, False
            else:
                b, use_lsh = clamped, True
        else:
            auto_b = select_lsh_bands(p, clean_t)
            if auto_b <= 0:
                b, use_lsh = 0, False
            else:
                b, use_lsh = auto_b, True
        return {"threshold": clean_t, "num_perm": p, "bands": b, "use_lsh": use_lsh}

    for threshold, num_perm, bands in itertools.product(
        [float("nan"), -1.0, 0.0, 0.25, 0.5, 0.8, 1.0, 2.0],
        [-1, 0, 1, 2, 3, 4, 64],
        [-1, 0, 1, 2, 3, 32, 64, 100],
    ):
        c.case()
        idx = new_index(threshold, num_perm, bands)
        c.check(0.0 <= idx["threshold"] <= 1.0, "threshold clamped to [0,1]")
        c.check(not math.isnan(idx["threshold"]), "threshold not NaN")
        c.check(idx["num_perm"] >= 1, "num_perm >= 1")
        c.check(0 <= idx["bands"] <= idx["num_perm"] // 2, "bands in 0..num_perm/2")
        if idx["use_lsh"]:
            c.check(idx["bands"] >= 1, "use_lsh implies bands >= 1")
            c.check(idx["num_perm"] // idx["bands"] >= 2, "use_lsh rows >= 2")
        if idx["threshold"] <= 0.0:
            c.eq(idx["use_lsh"], False, "threshold <= 0 disables LSH")
        if idx["num_perm"] < 2:
            c.eq(idx["use_lsh"], False, "num_perm < 2 disables LSH")

    # Exact Jaccard verification: no false positives, exact fallback no false negatives.
    def jaccard(a: list[int], b: list[int]) -> float:
        n = min(len(a), len(b))
        if n <= 0:
            return 0.0
        return sum(1 for i in range(n) if a[i] == b[i]) / n

    def minhash_find(stored: list[list[int]], sig: list[int], threshold: float,
                     num_perm: int, bands: int, use_lsh: bool) -> int | None:
        if not sig:
            return None
        if not use_lsh or threshold <= 0.0 or len(sig) < num_perm:
            for i, s in enumerate(stored):
                if s and jaccard(s, sig) >= threshold:
                    return i
            return None
        base_r = num_perm // bands
        rem = num_perm % bands
        checked = set()
        for b in range(bands):
            if b < rem:
                start, rows = b * (base_r + 1), base_r + 1
            else:
                start, rows = b * base_r + rem, base_r
            key = tuple(sig[start:start + rows])
            for i, s in enumerate(stored):
                if i in checked:
                    continue
                if len(s) >= num_perm and tuple(s[start:start + rows]) == key:
                    checked.add(i)
                    if s and jaccard(s, sig) >= threshold:
                        return i
        for i, s in enumerate(stored):
            if i not in checked and len(s) < num_perm and s and jaccard(s, sig) >= threshold:
                return i
        return None

    sigs = list(itertools.product([0, 1], repeat=4))
    for threshold in (0.0, 0.5, 0.8):
        for use_lsh, bands in ((False, 0), (True, 2)):
            for stored in itertools.product(sigs, repeat=2):
                for sig in sigs:
                    c.case()
                    res = minhash_find(list(stored), list(sig), threshold, 4, bands, use_lsh)
                    any_match = any(jaccard(list(s), list(sig)) >= threshold for s in stored)
                    if res is not None:
                        c.check(jaccard(list(stored[res]), list(sig)) >= threshold, "no false positives")
                    if not use_lsh:
                        c.eq(res is not None, any_match, "exact fallback no false negatives")
                    if threshold == 0.0:
                        c.eq(res is not None, any_match, "threshold 0 exact fallback")

    # Explicit bands LSH false-negative counterexample.
    A = [0, 1, 2, 3]
    B = [0, 2, 1, 3]
    c.case()
    c.eq(jaccard(A, B), 0.5, "A/B jaccard 0.5")
    c.eq(tuple(A[0:2]) == tuple(B[0:2]), False, "band 0 differs")
    c.eq(tuple(A[2:4]) == tuple(B[2:4]), False, "band 1 differs")
    res = minhash_find([A], B, 0.5, 4, 2, True)
    c.eq(res, None, "explicit 2-band LSH misses jaccard 0.5 pair")
    c.counterexample(
        "C4-CE1",
        "MinHashLshIndex with explicit bands=2, num_perm=4, threshold=0.5 has a false negative: "
        "A=[0,1,2,3] and B=[0,2,1,3] have exact MinHash Jaccard 0.5 >= threshold but share no band key; "
        "auto band selection returns 0 for this configuration and falls back to exact scan",
        {"num_perm": 4, "bands": 2, "threshold": 0.5, "A": A, "B": B, "jaccard": 0.5, "found": None},
    )
    c.case()
    c.eq(select_lsh_bands(4, 0.5), 0, "auto bands falls back to exact scan for num_perm=4 threshold=0.5")


# ---------------------------------------------------------------------------
# C5: ArchiveFilter semantics
# ---------------------------------------------------------------------------

def normalize_timestamp(raw: str) -> str | None:
    s = raw.strip()
    # WarcDate::parse: ISO 8601 UTC with at least 20 chars, YYYY-MM-DDTHH:MM:SSZ
    if len(s) >= 20 and s[4] == "-" and s[7] == "-" and s[10] == "T" and s[13] == ":" and s[16] == ":" and s[-1] == "Z":
        try:
            y, mo, d = int(s[0:4]), int(s[5:7]), int(s[8:10])
            h, mi, se = int(s[11:13]), int(s[14:16]), int(s[17:19])
            if len(s) > 20:
                if s[19] != "." or not s[20:-1].isdigit() or not (1 <= len(s[20:-1]) <= 9):
                    return None
            # calendar validation
            import datetime
            datetime.datetime(y, mo, d, h, mi, se)
            return f"{y:04d}{mo:02d}{d:02d}{h:02d}{mi:02d}{se:02d}"
        except ValueError:
            return None
    # parse_cdxj_timestamp: exactly 14 digits
    if len(s) == 14 and s.isdigit():
        try:
            import datetime
            datetime.datetime(int(s[0:4]), int(s[4:6]), int(s[6:8]),
                              int(s[8:10]), int(s[10:12]), int(s[12:14]))
            return s
        except ValueError:
            return None
    return None


def matches_filter(record: dict, flt: dict) -> bool:
    if flt.get("warc_types") is not None:
        if record.get("wtype") not in flt["warc_types"]:
            return False
    if flt.get("surt_prefix") is not None:
        uri = record.get("uri")
        if uri is None:
            return False
        surt = record.get("surt")
        if surt is None:
            return False
        if not surt.startswith(flt["surt_prefix"]):
            return False
    mime = record.get("mime")
    if flt.get("mime_prefix") is not None:
        target = flt["mime_prefix"].strip().lower()
        if mime is None or not mime.startswith(target):
            return False
    if flt.get("status_min") is not None or flt.get("status_max") is not None:
        st = record.get("status")
        if st is None:
            return False
        if flt.get("status_min") is not None and st < flt["status_min"]:
            return False
        if flt.get("status_max") is not None and st > flt["status_max"]:
            return False
    if flt.get("date_from") is not None or flt.get("date_to") is not None:
        raw_date = record.get("date")
        if raw_date is None:
            return False
        rec_ts = normalize_timestamp(raw_date)
        if rec_ts is None:
            return False
        if flt.get("date_from") is not None:
            lo = normalize_timestamp(flt["date_from"])
            if lo is None or rec_ts < lo:
                return False
        if flt.get("date_to") is not None:
            hi = normalize_timestamp(flt["date_to"])
            if hi is None or rec_ts > hi:
                return False
    return True


def check_filter(c: Checker) -> None:
    records = [
        {"wtype": "response", "uri": "https://example.org/a", "surt": "org,example)/a",
         "mime": "text/html", "status": 200, "date": "2026-12-07T10:00:00Z"},
        {"wtype": "response", "uri": "https://example.org/b", "surt": "org,example)/b",
         "mime": "application/json", "status": 404, "date": "2026-12-07T10:00:00.123456Z"},
        {"wtype": "resource", "uri": "https://example.org/c", "surt": "org,example)/c",
         "mime": None, "status": None, "date": "20261207100000"},
        {"wtype": "warcinfo", "uri": None, "surt": None, "mime": None, "status": None,
         "date": "2026-12-07T09:59:59Z"},
        {"wtype": "response", "uri": "https://example.org/d", "surt": "org,example)/d",
         "mime": "text/html", "status": 200, "date": "not-a-date"},
    ]
    for rec in records:
        c.case()
        c.eq(matches_filter(rec, {}), True, "all() matches every record")
        c.eq(matches_filter(rec, {"warc_types": []}), False, "empty warc_types matches nothing")
        c.eq(matches_filter(rec, {"surt_prefix": ""}), rec["surt"] is not None, "empty surt prefix matches valid surt")
        c.eq(matches_filter(rec, {"mime_prefix": "TEXT/"}), (rec["mime"] or "").startswith("text/"), "mime prefix case-insensitive")
        c.eq(matches_filter(rec, {"status_min": 200, "status_max": 299}),
             rec["status"] is not None and 200 <= rec["status"] <= 299, "status inclusive range")
        c.eq(matches_filter(rec, {"date_from": "2026-12-07T10:00:00Z"}),
             normalize_timestamp(rec["date"] or "") is not None and normalize_timestamp(rec["date"]) >= "20261207100000",
             "date_from inclusive")
        c.eq(matches_filter(rec, {"date_to": "2026-12-07T10:00:00Z"}),
             normalize_timestamp(rec["date"] or "") is not None and normalize_timestamp(rec["date"]) <= "20261207100000",
             "date_to inclusive")
        c.eq(matches_filter(rec, {"date_from": "2026-12-07T10:00:01Z", "date_to": "2026-12-07T10:00:00Z"}),
             False, "inverted date range matches nothing")

    # 17-digit CDXJ timestamps are rejected by normalize_timestamp.
    c.case()
    c.eq(normalize_timestamp("20261207100000123"), None, "17-digit timestamp rejected")
    c.eq(normalize_timestamp("20261207100000"), "20261207100000", "14-digit timestamp accepted")
    c.eq(normalize_timestamp("2026-12-07T10:00:00Z"), "20261207100000", "ISO timestamp accepted")
    rec = records[0]
    c.eq(matches_filter(rec, {"date_from": "20261207100000123"}), False, "17-digit date_from matches nothing")
    c.eq(matches_filter(rec, {"date_to": "20261207100000123"}), False, "17-digit date_to matches nothing")
    c.counterexample(
        "C5-CE1",
        "pipeline/filter.mbt normalize_timestamp rejects 17-digit CDXJ timestamps (parse_cdxj_timestamp "
        "requires exactly 14 digits), so date_from/date_to filters using 17-digit timestamps return false "
        "for every record, while wacz_remote/replay accept 14-17 digit timestamps",
        {"date_from": "20261207100000123", "record_date": "2026-12-07T10:00:00Z", "matches": False},
    )

    # filter_records include_warcinfo semantics.
    for include in (False, True):
        for flt in ({}, {"warc_types": ["response"]}, {"status_min": 200, "status_max": 299}):
            c.case()
            out = []
            for rec in records:
                is_warcinfo = rec["wtype"] == "warcinfo"
                if (include and is_warcinfo) or matches_filter(rec, flt):
                    out.append(rec)
            if not include:
                c.check(all(matches_filter(r, flt) for r in out), "without include_warcinfo all match")
            else:
                c.check(all(r["wtype"] == "warcinfo" or matches_filter(r, flt) for r in out),
                        "with include_warcinfo only warcinfo exempt")
                c.eq(sum(1 for r in out if r["wtype"] == "warcinfo"),
                     sum(1 for r in records if r["wtype"] == "warcinfo"), "all warcinfo preserved")


# ---------------------------------------------------------------------------
# C6: apply_quality_profile ordering and reason prefixes
# ---------------------------------------------------------------------------

def apply_quality_profile(profile: str, text: str, verdicts: dict) -> dict:
    gq = verdicts["gopher_quality"]
    gr = verdicts["gopher_repetition"]
    fw = verdicts["fineweb_quality"]
    c4 = verdicts["c4"]
    if profile == "Basic":
        return {"text": text, "passed": True, "reason": ""}
    if profile == "Gopher":
        if not gq["passed"]:
            return {"text": text, "passed": False, "reason": "gopher_quality: " + gq["reason"]}
        if not gr["passed"]:
            return {"text": text, "passed": False, "reason": "gopher_repetition: " + gr["reason"]}
        return {"text": text, "passed": True, "reason": ""}
    if profile == "C4":
        if not c4["passed"]:
            return {"text": c4["text"], "passed": False, "reason": "c4: " + c4["reason"]}
        return {"text": c4["text"], "passed": True, "reason": ""}
    if profile == "FineWeb":
        if not gr["passed"]:
            return {"text": text, "passed": False, "reason": "gopher_repetition: " + gr["reason"]}
        if not fw["passed"]:
            return {"text": text, "passed": False, "reason": "fineweb_quality: " + fw["reason"]}
        if not gq["passed"]:
            return {"text": text, "passed": False, "reason": "gopher_quality: " + gq["reason"]}
        return {"text": text, "passed": True, "reason": ""}
    if profile == "Strict":
        if not c4["passed"]:
            return {"text": c4["text"], "passed": False, "reason": "c4: " + c4["reason"]}
        filtered = c4["text"]
        if not gr["passed"]:
            return {"text": filtered, "passed": False, "reason": "gopher_repetition: " + gr["reason"]}
        if not fw["passed"]:
            return {"text": filtered, "passed": False, "reason": "fineweb_quality: " + fw["reason"]}
        if not gq["passed"]:
            return {"text": filtered, "passed": False, "reason": "gopher_quality: " + gq["reason"]}
        return {"text": filtered, "passed": True, "reason": ""}
    raise ValueError(profile)


def check_quality_profiles(c: Checker) -> None:
    profiles = ["Basic", "Gopher", "C4", "FineWeb", "Strict"]
    prefixes = ("gopher_quality: ", "gopher_repetition: ", "fineweb_quality: ", "c4: ")
    for profile in profiles:
        for gq_ok, gr_ok, fw_ok, c4_ok in itertools.product((False, True), repeat=4):
            c.case()
            verdicts = {
                "gopher_quality": {"passed": gq_ok, "reason": "gq"},
                "gopher_repetition": {"passed": gr_ok, "reason": "gr"},
                "fineweb_quality": {"passed": fw_ok, "reason": "fw"},
                "c4": {"passed": c4_ok, "text": "rewritten", "reason": "c4r"},
            }
            out = apply_quality_profile(profile, "original", verdicts)
            if out["passed"]:
                c.eq(out["reason"], "", "passed reason empty")
            else:
                c.check(out["reason"].startswith(prefixes), "failed reason has known prefix")
            if profile == "Basic":
                c.eq(out["passed"], True, "Basic always passes")
                c.eq(out["text"], "original", "Basic preserves text")
            if profile in ("C4", "Strict"):
                c.eq(out["text"], "rewritten", "C4/Strict return rewritten text")
            else:
                c.eq(out["text"], "original", "non-C4 profiles preserve text")
            if profile == "Gopher":
                if not gq_ok:
                    c.check(out["reason"].startswith("gopher_quality: "), "Gopher checks quality first")
                elif not gr_ok:
                    c.check(out["reason"].startswith("gopher_repetition: "), "Gopher checks repetition second")
            if profile == "FineWeb":
                if not gr_ok:
                    c.check(out["reason"].startswith("gopher_repetition: "), "FineWeb checks repetition first")
                elif not fw_ok:
                    c.check(out["reason"].startswith("fineweb_quality: "), "FineWeb checks fineweb second")
                elif not gq_ok:
                    c.check(out["reason"].startswith("gopher_quality: "), "FineWeb checks gopher quality third")
            if profile == "Strict":
                if not c4_ok:
                    c.check(out["reason"].startswith("c4: "), "Strict checks C4 first")
                elif not gr_ok:
                    c.check(out["reason"].startswith("gopher_repetition: "), "Strict checks repetition second")
                elif not fw_ok:
                    c.check(out["reason"].startswith("fineweb_quality: "), "Strict checks fineweb third")
                elif not gq_ok:
                    c.check(out["reason"].startswith("gopher_quality: "), "Strict checks gopher quality fourth")

    # Docs threshold table matches source constants.
    docs = (ROOT / "docs/CORPUS_EVAL.md").read_text(encoding="utf-8")
    for token in ["0.30", "0.20", "0.18", "0.16", "0.15", "0.10", "50–100,000", "3–10",
                  "0.12", "0.67", "0.01", "5 sentences"]:
        c.case()
        c.check(token in docs, f"docs/CORPUS_EVAL.md documents threshold {token}")


# ---------------------------------------------------------------------------
# C7: align_utf8_cut
# ---------------------------------------------------------------------------

def align_html(data: bytes, cut: int) -> int:
    if cut <= 0:
        return 0
    lead = cut - 1
    while lead >= 0 and cut - lead <= 4 and (data[lead] & 0xC0) == 0x80:
        lead -= 1
    if lead >= 0:
        b = data[lead]
        if 0xC0 <= b <= 0xDF:
            expected = 2
        elif 0xE0 <= b <= 0xEF:
            expected = 3
        elif 0xF0 <= b <= 0xF7:
            expected = 4
        else:
            expected = 1
        if expected > 1 and lead + expected > cut:
            return lead
    return cut


def align_export(data: bytes, cut: int) -> int:
    bound = min(cut, len(data))
    if bound <= 0:
        return 0
    lead = bound - 1
    while lead >= 0 and bound - lead <= 4 and (data[lead] & 0xC0) == 0x80:
        lead -= 1
    if lead >= 0:
        b = data[lead]
        if 0xC2 <= b <= 0xDF:
            expected = 2
        elif 0xE0 <= b <= 0xEF:
            expected = 3
        elif 0xF0 <= b <= 0xF4:
            expected = 4
        else:
            expected = 1
        if expected > 1 and lead + expected > bound:
            return lead
    return bound


def is_valid_utf8_boundary(data: bytes, cut: int) -> bool:
    if cut <= 0 or cut >= len(data):
        return True
    return (data[cut] & 0xC0) != 0x80


def check_align_utf8_cut(c: Checker) -> None:
    # Generate valid UTF-8 strings from ASCII, 2/3/4-byte sequences.
    units = [b"a", b"\xc2\xa2", b"\xe2\x82\xac", b"\xf0\x9f\x9a\x80"]
    for n in range(4):
        for combo in itertools.product(units, repeat=n):
            data = b"".join(combo)
            for cut in range(0, len(data) + 1):
                c.case()
                h = align_html(data, cut)
                e = align_export(data, cut)
                c.eq(h, e, "html and export align agree on valid UTF-8")
                c.check(0 <= h <= cut, "cut in range")
                c.check(is_valid_utf8_boundary(data, h), "result is valid UTF-8 boundary")
                if cut == len(data):
                    c.eq(h, cut, "cut at end unchanged")

    # Invalid lead bytes C0/C1/F5-F7: html treats as 2/4-byte, export as 1-byte.
    for data, cut in [
        (b"\xc0\x80", 1), (b"\xc1\xbf", 1),
        (b"\xf5\x80\x80\x80", 2), (b"\xf7\x80\x80\x80", 2),
    ]:
        c.case()
        h = align_html(data, cut)
        e = align_export(data, cut)
        c.check(h != e, "html/export differ on invalid lead byte")
    c.counterexample(
        "C7-CE1",
        "corpus/html.mbt align_utf8_cut treats C0/C1 as 2-byte and F5-F7 as 4-byte leads, while "
        "pipeline/export.mbt treats only C2-DF as 2-byte and F0-F4 as 4-byte; on invalid UTF-8 bytes "
        "the two cut positions differ (html also does not clamp cut to data.length())",
        {"data": "c0 80", "cut": 1, "html_cut": align_html(b"\xc0\x80", 1), "export_cut": align_export(b"\xc0\x80", 1)},
    )
    c.case()
    c.eq(align_export(b"\xc0\x80", 5), 2, "export clamps cut to data length")
    c.counterexample(
        "C7-CE2",
        "corpus/html.mbt align_utf8_cut does not clamp cut to data.length(), while pipeline/export.mbt "
        "clamps bound = min(cut, data.length()); callers passing cut > len get different behavior",
        {"data": "c0 80", "cut": 5, "export_cut": 2, "html_unclamped": True},
    )


# ---------------------------------------------------------------------------
# C8: decode_numeric_entity
# ---------------------------------------------------------------------------

WIN1252_MAP = {
    0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026,
    0x86: 0x2020, 0x87: 0x2021, 0x88: 0x02C6, 0x89: 0x2030, 0x8A: 0x0160,
    0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018, 0x92: 0x2019,
    0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014,
    0x98: 0x02DC, 0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A, 0x9C: 0x0153,
    0x9E: 0x017E, 0x9F: 0x0178,
}
WIN1252_OMIT = {0x81, 0x8D, 0x8F, 0x90, 0x9D}
OMITTED_CONTROLS = set(range(0x01, 0x09)) | {0x0B, 0x0C} | set(range(0x0E, 0x20)) | {0x7F}


def decode_numeric_entity(raw: str, start: int, end: int) -> tuple[str, int]:
    if start >= end:
        return ("Invalid", 0)
    first = ord(raw[start])
    cp = 0
    if first in (120, 88):
        if start + 1 >= end:
            return ("Invalid", 0)
        for k in range(start + 1, end):
            c = ord(raw[k])
            if 48 <= c <= 57:
                digit = c - 48
            elif 97 <= c <= 102:
                digit = 10 + c - 97
            elif 65 <= c <= 70:
                digit = 10 + c - 65
            else:
                return ("Invalid", 0)
            if cp > 0x10FFFF:
                return ("Invalid", 0)
            cp = cp * 16 + digit
    else:
        for k in range(start, end):
            c = ord(raw[k])
            if c < 48 or c > 57:
                return ("Invalid", 0)
            if cp > 0x10FFFF:
                return ("Invalid", 0)
            cp = cp * 10 + (c - 48)
    if cp <= 0 or cp > 0x10FFFF or 0xD800 <= cp <= 0xDFFF:
        return ("Invalid", 0)
    if cp in OMITTED_CONTROLS:
        return ("Omit", cp)
    if 0x80 <= cp <= 0x9F:
        if cp in WIN1252_OMIT:
            return ("Omit", cp)
        return ("Emit", WIN1252_MAP[cp])
    return ("Emit", cp)


def check_decode_numeric_entity(c: Checker) -> None:
    # Exhaustive over decimal and hex for 0..0x2200 plus boundaries.
    cps = list(range(0, 0x2200)) + [0xD7FF, 0xD800, 0xDBFF, 0xDC00, 0xDFFF, 0xE000, 0x10FFFF, 0x110000, 0xFFFFFFFF]
    for cp in cps:
        for raw in (str(cp), "x" + format(cp, "x"), "X" + format(cp, "X"), "0" * 6 + str(cp)):
            c.case()
            kind, out = decode_numeric_entity(raw, 0, len(raw))
            if kind == "Emit":
                c.check(1 <= out <= 0x10FFFF, "Emit valid scalar")
                c.check(not (0xD800 <= out <= 0xDFFF), "Emit not surrogate")
                c.check(out != 0, "Emit not NUL")
                c.check(out not in OMITTED_CONTROLS, "Emit not omitted control")
                if 0x80 <= cp <= 0x9F:
                    c.check(out not in range(0x80, 0xA0), "C1 mapped out of C1 range")
                    c.eq(out, WIN1252_MAP[cp], "Win1252 mapping exact")
                else:
                    c.eq(out, cp, "Emit preserves scalar")
            elif kind == "Omit":
                c.check(cp in OMITTED_CONTROLS or cp in WIN1252_OMIT, "Omit only omitted controls/C1")
            else:
                c.check(cp == 0 or cp > 0x10FFFF or 0xD800 <= cp <= 0xDFFF, "Invalid only NUL/surrogate/out-of-range")
    # Parse errors and malformed references.
    for raw in ["", "x", "X", "g", "12a", "x1g", "-1", "+1", " 1", "1 ", "x 1", "0x10"]:
        c.case()
        kind, _ = decode_numeric_entity(raw, 0, len(raw))
        c.eq(kind, "Invalid", f"malformed numeric reference {raw!r} invalid")
    # Huge overflow.
    c.case()
    c.eq(decode_numeric_entity("9" * 100, 0, 100)[0], "Invalid", "huge decimal overflow invalid")
    c.eq(decode_numeric_entity("f" * 100, 0, 100)[0], "Invalid", "huge hex overflow invalid")
    # Win1252 exact table.
    for cp, mapped in WIN1252_MAP.items():
        c.case()
        c.eq(decode_numeric_entity(str(cp), 0, len(str(cp))), ("Emit", mapped), f"Win1252 {cp:#x}")
    for cp in WIN1252_OMIT:
        c.case()
        c.eq(decode_numeric_entity(str(cp), 0, len(str(cp))), ("Omit", cp), f"Win1252 omit {cp:#x}")


# ---------------------------------------------------------------------------
# C9: detect_script_language
# ---------------------------------------------------------------------------

def detect_script_language_counts(cjk: int, kana: int, hangul: int, latin: int,
                                  cyrillic: int, arabic: int) -> str:
    total = cjk + kana + hangul + latin + cyrillic + arabic
    if total == 0:
        return "unknown"
    threshold = total * 6
    cjk_kana = kana + cjk
    if (kana > 0 and cjk == 0 and kana * 10 >= threshold) or (
        kana >= 3 and kana * 20 >= cjk_kana and cjk_kana * 10 >= threshold
    ):
        return "ja"
    if cjk * 10 >= threshold:
        return "zh"
    if hangul * 10 >= threshold:
        return "ko"
    if latin * 10 >= threshold:
        return "en"
    if cyrillic * 10 >= threshold:
        return "ru"
    if arabic * 10 >= threshold:
        return "ar"
    return "mixed"


def check_language_detection(c: Checker) -> None:
    langs = {"unknown", "ja", "zh", "ko", "en", "ru", "ar", "mixed"}
    for counts in itertools.product(range(0, 5), repeat=6):
        c.case()
        cjk, kana, hangul, latin, cyrillic, arabic = counts
        lang = detect_script_language_counts(*counts)
        c.check(lang in langs, "language in known set")
        total = sum(counts)
        if total == 0:
            c.eq(lang, "unknown", "empty text unknown")
        else:
            c.check(lang != "unknown", "non-empty text not unknown")
        if lang == "ja":
            c.check(kana > 0, "ja has kana")
            c.check(
                (cjk == 0 and kana * 10 >= total * 6)
                or (kana >= 3 and kana * 20 >= cjk + kana and (cjk + kana) * 10 >= total * 6),
                "ja condition",
            )
        if lang == "zh":
            c.check(cjk * 10 >= total * 6, "zh share >= 60%")
        if lang == "ko":
            c.check(hangul * 10 >= total * 6, "ko share >= 60%")
        if lang == "en":
            c.check(latin * 10 >= total * 6, "en share >= 60%")
        if lang == "ru":
            c.check(cyrillic * 10 >= total * 6, "ru share >= 60%")
        if lang == "ar":
            c.check(arabic * 10 >= total * 6, "ar share >= 60%")
        if lang == "mixed":
            c.check(cjk * 10 < total * 6 and hangul * 10 < total * 6 and latin * 10 < total * 6
                    and cyrillic * 10 < total * 6 and arabic * 10 < total * 6, "mixed no 60% script")
    # Pure script controls.
    for counts, expected in [
        ((0, 0, 0, 0, 0, 0), "unknown"),
        ((0, 5, 0, 0, 0, 0), "ja"),
        ((5, 0, 0, 0, 0, 0), "zh"),
        ((0, 0, 5, 0, 0, 0), "ko"),
        ((0, 0, 0, 5, 0, 0), "en"),
        ((0, 0, 0, 0, 5, 0), "ru"),
        ((0, 0, 0, 0, 0, 5), "ar"),
        ((5, 5, 0, 0, 0, 0), "ja"),
    ]:
        c.case()
        c.eq(detect_script_language_counts(*counts), expected, f"pure script {counts}")


def main() -> int:
    ok = True
    ok &= run_model("corpus-stats", check_corpus_stats)
    ok &= run_model("corpus-config", check_config_sanitization)
    ok &= run_model("corpus-simhash", check_simhash_pigeonhole)
    ok &= run_model("corpus-minhash", check_minhash_bands)
    ok &= run_model("corpus-filter", check_filter)
    ok &= run_model("corpus-quality-profiles", check_quality_profiles)
    ok &= run_model("corpus-align-utf8", check_align_utf8_cut)
    ok &= run_model("corpus-numeric-entity", check_decode_numeric_entity)
    ok &= run_model("corpus-language", check_language_detection)
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
