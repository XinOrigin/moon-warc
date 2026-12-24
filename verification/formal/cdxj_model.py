"""Executable formal model of CDXJ timestamps and index lookup in cdxj/cdxj.mbt.

Models:
  * timestamp_to_epoch_seconds (cdxj.mbt:128-176) and the calendar helpers
    is_leap_year / days_in_month / parse_digits_slice
  * is_valid_cdxj_timestamp (cdxj.mbt:367-378) and the 14-digit calendar
    validation it delegates to (header/date.mbt:171-205)
  * compare_entries (cdxj.mbt:454-481), lower_bound_surt (522-534),
    lookup_exact (538-553), lookup_prefix (557-569), lookup_closest (573-605)

Checked invariants (see README.md for source-line mapping):
  C1  timestamp_to_epoch_seconds matches Python's proleptic Gregorian
      calendar for every valid date in a complete 400-year Gregorian era
      (years 1..400, 146,097 days), plus 1900..2100 and 9998..9999 (the era
      formula is periodic modulo 400 years, so all leap/century patterns are
      covered), and rejects every invalid calendar component / non-digit /
      wrong length
  C2  epoch conversion is strictly monotonic across consecutive days and
      agrees with datetime for all times of day on representative dates
  C3  is_valid_cdxj_timestamp accepts exactly 14..17 ASCII digits whose first
      14 digits form a valid calendar timestamp
  C4  compare_entries is a total order (irreflexive, antisymmetric,
      transitive, total on distinct entries) matching the documented key
      (surt, timestamp, offset, warc_type, url, digest with None < Some)
  C5  lower_bound_surt returns the first index with surt >= target
  C6  lookup_exact / lookup_prefix return exactly the linear-filter matches,
      contiguously, in index order
  C7  lookup_closest returns a matching entry minimizing |epoch - target|;
      ties keep the earliest sorted entry; an invalid target returns the
      first match

Run `python3 verification/formal/cdxj_model.py`; `--search-timestamp <ts>`
prints the model vs reference result for one timestamp (counterexample helper).
"""

from __future__ import annotations

import argparse
import datetime
import sys

from checklib import Checker, CheckFailure, run_main

I64_MAX = 9223372036854775807


def parse_digits_slice(s: str, start: int, length: int):
    if start < 0 or length <= 0 or start + length > len(s):
        return None
    part = s[start:start + length]
    if not (part.isascii() and part.isdigit()):
        return None
    return int(part)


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


def timestamp_to_epoch_seconds(ts: str):
    if len(ts) != 14:
        return None
    year = parse_digits_slice(ts, 0, 4)
    if year is None:
        return None
    month = parse_digits_slice(ts, 4, 2)
    if month is None:
        return None
    day = parse_digits_slice(ts, 6, 2)
    if day is None:
        return None
    hour = parse_digits_slice(ts, 8, 2)
    if hour is None:
        return None
    minute = parse_digits_slice(ts, 10, 2)
    if minute is None:
        return None
    second = parse_digits_slice(ts, 12, 2)
    if second is None:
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


def parse_cdxj_timestamp_ok(ts: str) -> bool:
    """WarcDate::parse_cdxj_timestamp (header/date.mbt:171-205) on a 14-char string."""
    raw = ts.strip()
    if len(raw) != 14:
        return False
    year = parse_digits_slice(raw, 0, 4)
    month = parse_digits_slice(raw, 4, 2)
    day = parse_digits_slice(raw, 6, 2)
    hour = parse_digits_slice(raw, 8, 2)
    minute = parse_digits_slice(raw, 10, 2)
    second = parse_digits_slice(raw, 12, 2)
    if None in (year, month, day, hour, minute, second):
        return False
    if year < 1 or month < 1 or month > 12:
        return False
    if day < 1 or day > days_in_month(year, month):
        return False
    if hour > 23 or minute > 59 or second > 59:
        return False
    return True


def is_valid_cdxj_timestamp(ts: str) -> bool:
    if len(ts) < 14 or len(ts) > 17:
        return False
    for ch in ts:
        c = ord(ch)
        if c < 48 or c > 57:
            return False
    return parse_cdxj_timestamp_ok(ts[:14])


def compare_entries(a: dict, b: dict) -> int:
    for key in ("surt", "timestamp"):
        if a[key] != b[key]:
            return -1 if a[key] < b[key] else 1
    if a["offset"] != b["offset"]:
        return -1 if a["offset"] < b["offset"] else 1
    for key in ("warc_type", "url"):
        if a[key] != b[key]:
            return -1 if a[key] < b[key] else 1
    da, db = a["digest"], b["digest"]
    if da is not None and db is not None:
        if da != db:
            return -1 if da < db else 1
        return 0
    if da is None and db is not None:
        return -1
    if da is not None and db is None:
        return 1
    return 0


def lower_bound_surt(entries: list[dict], target: str) -> int:
    lo, hi = 0, len(entries)
    while lo < hi:
        mid = lo + (hi - lo) // 2
        if entries[mid]["surt"] < target:
            lo = mid + 1
        else:
            hi = mid
    return lo


def lookup_exact(entries: list[dict], key: str) -> list[dict]:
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


def lookup_closest(entries: list[dict], key: str, target_timestamp: str):
    matches = lookup_exact(entries, key)
    if not matches:
        return None
    target_sec = timestamp_to_epoch_seconds(target_timestamp.strip())
    if target_sec is None:
        return matches[0]
    best = matches[0]
    best_epoch = timestamp_to_epoch_seconds(best["timestamp"])
    best_diff = I64_MAX if best_epoch is None else abs(best_epoch - target_sec)
    for i in range(1, len(matches)):
        cand = matches[i]
        cand_epoch = timestamp_to_epoch_seconds(cand["timestamp"])
        diff = I64_MAX if cand_epoch is None else abs(cand_epoch - target_sec)
        if diff < best_diff:
            best = cand
            best_diff = diff
    return best


def _fmt(y: int, m: int, d: int, hh: int = 0, mm: int = 0, ss: int = 0) -> str:
    return f"{y:04d}{m:02d}{d:02d}{hh:02d}{mm:02d}{ss:02d}"


EPOCH_ORDINAL = datetime.date(1970, 1, 1).toordinal()


def date_domain():
    """Complete 400-year era plus century/edge years (periodic modulo 400)."""
    for year in range(1, 401):
        for month in range(1, 13):
            for day in range(1, days_in_month(year, month) + 1):
                yield year, month, day
    for year in range(1900, 2101):
        for month in range(1, 13):
            for day in range(1, days_in_month(year, month) + 1):
                yield year, month, day
    for year in range(9998, 10000):
        for month in range(1, 13):
            for day in range(1, days_in_month(year, month) + 1):
                yield year, month, day


def check_timestamps(chk: Checker) -> None:
    # C1/C2: every valid date in the domain at 00:00:00, checked against
    # Python's proleptic Gregorian ordinal.
    prev_epoch = None
    prev_ordinal = None
    for year, month, day in date_domain():
        ts = _fmt(year, month, day)
        got = timestamp_to_epoch_seconds(ts)
        try:
            ordinal = datetime.date(year, month, day).toordinal()
        except ValueError:
            raise CheckFailure(f"[cdxj] C1 model accepted invalid calendar date {ts}")
        want = (ordinal - EPOCH_ORDINAL) * 86400
        chk.case()
        if got != want:
            raise CheckFailure(
                f"[cdxj] C1 mismatch for {ts}: got {got}, want {want}"
            )
        if prev_epoch is not None:
            step = (ordinal - prev_ordinal) * 86400
            if got != prev_epoch + step:
                raise CheckFailure(
                    f"[cdxj] C2 non-monotonic day step at {ts}: {prev_epoch} -> {got}"
                )
        prev_epoch = got
        prev_ordinal = ordinal
    # C1: invalid calendar components are rejected.
    for year in (0, 1, 2000, 1900, 2024, 9999):
        for month in range(0, 14):
            for day in range(0, 33):
                ts = _fmt(year, month, day)
                got = timestamp_to_epoch_seconds(ts)
                valid = (
                    1 <= year <= 9999
                    and 1 <= month <= 12
                    and 1 <= day <= days_in_month(year, month)
                )
                chk.case()
                if valid:
                    chk.check(got is not None, f"C1 rejected valid date {ts}")
                else:
                    chk.check(got is None, f"C1 accepted invalid date {ts} -> {got}")
    # C1: hour/minute/second boundaries (each field independently and combined).
    base = "20240229120000"
    for hh in range(0, 100):
        ts = f"20240229{hh:02d}0000"
        chk.case()
        chk.eq(timestamp_to_epoch_seconds(ts) is not None, hh <= 23, f"C1 hour {hh}")
    for mm in range(0, 100):
        ts = f"2024022912{mm:02d}00"
        chk.case()
        chk.eq(timestamp_to_epoch_seconds(ts) is not None, mm <= 59, f"C1 minute {mm}")
    for ss in range(0, 100):
        ts = f"202402291200{ss:02d}"
        chk.case()
        chk.eq(timestamp_to_epoch_seconds(ts) is not None, ss <= 59, f"C1 second {ss}")
    # C2: all times of day on representative dates (epoch, leap day).
    for y, m, d in ((1970, 1, 1), (2000, 2, 29)):
        day_epoch = timestamp_to_epoch_seconds(_fmt(y, m, d))
        for hh in range(24):
            for mm in range(60):
                for ss in range(60):
                    ts = _fmt(y, m, d, hh, mm, ss)
                    got = timestamp_to_epoch_seconds(ts)
                    want = day_epoch + hh * 3600 + mm * 60 + ss
                    chk.case()
                    if got != want:
                        raise CheckFailure(f"[cdxj] C2 time-of-day mismatch for {ts}")
    # C1: wrong lengths and non-digits.
    for ts in ("", "2020", "2020010100000", "202001010000000", "20200101000000 ",
               "2020010100000a", "2020-01-01T00:00:00", "00000101000000"):
        chk.case()
        chk.check(timestamp_to_epoch_seconds(ts) is None, f"C1 accepted malformed {ts!r}")
    # C3: is_valid_cdxj_timestamp on all valid dates (length 14) and suffixes.
    for year, month, day in date_domain():
        ts = _fmt(year, month, day)
        chk.case()
        chk.check(is_valid_cdxj_timestamp(ts), f"C3 rejected valid {ts}")
    # Suffix lengths 15..17 on a representative date range + all 1000 suffixes.
    for year in range(1970, 2101):
        for month in range(1, 13):
            for day in range(1, days_in_month(year, month) + 1):
                base_ts = _fmt(year, month, day)
                for suffix in ("0", "00", "000"):
                    chk.case()
                    chk.check(
                        is_valid_cdxj_timestamp(base_ts + suffix),
                        f"C3 rejected valid suffixed {base_ts + suffix}",
                    )
    for suffix in range(1000):
        ts = "20240229120000" + f"{suffix:03d}"
        chk.case()
        chk.check(is_valid_cdxj_timestamp(ts), f"C3 rejected valid suffix {ts}")
    # Invalid lengths and non-digit positions.
    for ts in ("", "2024022912000", "20240229120000" + "0" * 4, "20240229120000" + "0" * 5):
        chk.case()
        chk.check(not is_valid_cdxj_timestamp(ts), f"C3 accepted wrong length {ts!r}")
    valid = "20240229120000"
    for pos in range(17):
        for ch in ("a", " ", "-", "/", ":"):
            if pos < 14:
                mutated = valid[:pos] + ch + valid[pos + 1:]
            else:
                mutated = valid + "0" * (pos - 14) + ch
            chk.case()
            chk.check(not is_valid_cdxj_timestamp(mutated), f"C3 accepted non-digit {mutated!r}")
    for bad in ("00000101000000", "20240001000000", "20241301000000",
                "20240100000000", "20240230000000", "20230229000000",
                "20240101240000", "20240101126000", "20240101120060"):
        chk.case()
        chk.check(not is_valid_cdxj_timestamp(bad), f"C3 accepted invalid {bad}")


def _entry(surt: str, ts: str = "20200101000000", offset: int = 0,
           warc_type: str = "response", url: str = "u", digest=None) -> dict:
    return {
        "surt": surt, "timestamp": ts, "offset": offset,
        "warc_type": warc_type, "url": url, "digest": digest,
    }


def check_compare_entries(chk: Checker) -> None:
    entries = []
    for surt in ("a", "b"):
        for ts in ("20200101000000", "20200101000001"):
            for offset in (0, 1):
                for wt in ("response", "revisit"):
                    for url in ("u1", "u2"):
                        for digest in (None, "sha1:x", "sha1:y"):
                            entries.append(_entry(surt, ts, offset, wt, url, digest))
    # C4: irreflexive, antisymmetric, total on distinct entries.
    for a in entries:
        chk.case()
        chk.eq(compare_entries(a, a), 0, "C4 irreflexive")
        for b in entries:
            ab = compare_entries(a, b)
            ba = compare_entries(b, a)
            chk.case()
            chk.check(ab in (-1, 0, 1), "C4 sign")
            chk.eq(ab, -ba, "C4 antisymmetry")
            same = all(a[k] == b[k] for k in ("surt", "timestamp", "offset", "warc_type", "url", "digest"))
            chk.eq(ab == 0, same, "C4 zero iff equal")
    # C4: transitivity over a reduced set (64 entries -> 262k triples).
    small = []
    for surt in ("a", "b"):
        for ts in ("20200101000000", "20200101000001"):
            for offset in (0, 1):
                for wt in ("response", "revisit"):
                    for url in ("u1", "u2"):
                        for digest in (None, "sha1:x"):
                            small.append(_entry(surt, ts, offset, wt, url, digest))
    for a in small:
        for b in small:
            ab = compare_entries(a, b)
            for c in small:
                bc = compare_entries(b, c)
                ac = compare_entries(a, c)
                chk.case()
                if ab <= 0 and bc <= 0:
                    chk.check(ac <= 0, "C4 transitivity")
                if ab < 0 and bc < 0:
                    chk.check(ac < 0, "C4 strict transitivity")
    # C4: matches the documented tuple key.
    def key(e):
        return (e["surt"], e["timestamp"], e["offset"], e["warc_type"], e["url"],
                (0, "") if e["digest"] is None else (1, e["digest"]))
    for a in small[:20]:
        for b in small[:20]:
            ka, kb = key(a), key(b)
            want = -1 if ka < kb else (1 if ka > kb else 0)
            chk.case()
            chk.eq(compare_entries(a, b), want, "C4 tuple key order")


def _sorted_arrays(alphabet: list[str], max_len: int):
    def rec(prefix: list[str]):
        yield list(prefix)
        if len(prefix) == max_len:
            return
        for sym in alphabet:
            prefix.append(sym)
            yield from rec(prefix)
            prefix.pop()
    yield from rec([])


def check_lookup(chk: Checker) -> None:
    # C5/C6: exhaustive over sorted arrays of length 0..4 over 3 SURTs.
    for surts in _sorted_arrays(["a", "b", "c"], 4):
        entries = [_entry(s, ts=f"2020010100000{i}") for i, s in enumerate(surts)]
        entries.sort(key=lambda e: (e["surt"], e["timestamp"]))
        for target in ("", "a", "b", "c", "d", "aa", "ab", "ba", "cc"):
            lb = lower_bound_surt(entries, target)
            want_lb = next((i for i, e in enumerate(entries) if e["surt"] >= target), len(entries))
            chk.case()
            chk.eq(lb, want_lb, f"C5 lower_bound({surts},{target})")
            got_exact = lookup_exact(entries, target)
            want_exact = [e for e in entries if e["surt"] == target]
            chk.eq(got_exact, want_exact, f"C6 lookup_exact({surts},{target})")
            got_prefix = lookup_prefix(entries, target)
            want_prefix = [e for e in entries if e["surt"].startswith(target)]
            chk.eq(got_prefix, want_prefix, f"C6 lookup_prefix({surts},{target})")
            # Returned entries are contiguous in index order starting at lower_bound.
            if got_exact:
                start = entries.index(got_exact[0])
                chk.eq(start, lb, "C6 exact starts at lower_bound")
                chk.eq(entries[start:start + len(got_exact)], got_exact, "C6 exact contiguous")
            if got_prefix:
                start = entries.index(got_prefix[0])
                chk.eq(start, lb, "C6 prefix starts at lower_bound")
                chk.eq(entries[start:start + len(got_prefix)], got_prefix, "C6 prefix contiguous")
    # C6: arrays with repeated SURTs and varying timestamps/offsets.
    for surts in _sorted_arrays(["a", "b"], 4):
        entries = []
        for i, s in enumerate(surts):
            entries.append(_entry(s, ts=f"2020010100000{i % 2}", offset=i))
        entries.sort(key=lambda e: (e["surt"], e["timestamp"], e["offset"]))
        for target in ("a", "b", "c", "aa"):
            chk.case()
            chk.eq(lookup_exact(entries, target), [e for e in entries if e["surt"] == target], "C6 repeated exact")
            chk.eq(lookup_prefix(entries, target), [e for e in entries if e["surt"].startswith(target)], "C6 repeated prefix")
    # C7: lookup_closest exhaustive over matching-entry sequences.
    timestamps = [
        "20191231235959", "20200101000000", "20200101000001",
        "20200101000002", "20200102000000", "20210101000000",
    ]
    targets = [
        "20200101000000", "20200101000001", "20200101000030",
        "20200101120000", "20191231235959", "20210101000000",
        "20200102000000", "bad", "20200230000000",
    ]
    for n in range(1, 5):
        def rec(prefix: list[str]):
            if len(prefix) == n:
                yield list(prefix)
                return
            for ts in timestamps:
                prefix.append(ts)
                yield from rec(prefix)
                prefix.pop()
        for seq in rec([]):
            entries = [_entry("a", ts=ts, offset=i) for i, ts in enumerate(seq)]
            entries.sort(key=lambda e: (e["surt"], e["timestamp"], e["offset"]))
            for target in targets:
                got = lookup_closest(entries, "a", target)
                target_sec = timestamp_to_epoch_seconds(target.strip())
                if target_sec is None:
                    want = entries[0]
                else:
                    want = entries[0]
                    best_diff = abs(timestamp_to_epoch_seconds(want["timestamp"]) - target_sec)
                    for cand in entries[1:]:
                        diff = abs(timestamp_to_epoch_seconds(cand["timestamp"]) - target_sec)
                        if diff < best_diff:
                            want = cand
                            best_diff = diff
                chk.case()
                chk.eq(got, want, f"C7 lookup_closest({seq},{target})")
                if got is not None:
                    chk.check(got in entries, "C7 result is a match")
                    if target_sec is not None:
                        got_diff = abs(timestamp_to_epoch_seconds(got["timestamp"]) - target_sec)
                        for cand in entries:
                            cand_diff = abs(timestamp_to_epoch_seconds(cand["timestamp"]) - target_sec)
                            chk.check(got_diff <= cand_diff, "C7 minimal distance")
    # C7: no match -> None; invalid target -> first match.
    chk.case()
    chk.check(lookup_closest([_entry("a")], "b", "20200101000000") is None, "C7 no match")
    entries = [_entry("a", ts="20200101000000"), _entry("a", ts="20200102000000")]
    chk.eq(lookup_closest(entries, "a", "not-a-timestamp"), entries[0], "C7 invalid target")


def search_timestamp(ts: str) -> int:
    got = timestamp_to_epoch_seconds(ts)
    ref = None
    if len(ts) == 14 and ts.isdigit():
        try:
            y, mo, d = int(ts[0:4]), int(ts[4:6]), int(ts[6:8])
            hh, mm, ss = int(ts[8:10]), int(ts[10:12]), int(ts[12:14])
            dt = datetime.datetime(y, mo, d, hh, mm, ss, tzinfo=datetime.timezone.utc)
            ref = int((dt - datetime.datetime(1970, 1, 1, tzinfo=datetime.timezone.utc)).total_seconds())
        except ValueError:
            ref = None
    print(f"timestamp={ts} model={got} reference={ref} valid={is_valid_cdxj_timestamp(ts)}")
    return 0 if got == ref else 1


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--search-timestamp", help="check one timestamp against the reference")
    args = parser.parse_args()
    if args.search_timestamp is not None:
        sys.exit(search_timestamp(args.search_timestamp))
    chk = Checker("cdxj")
    check_timestamps(chk)
    check_compare_entries(chk)
    check_lookup(chk)
    chk.done()


if __name__ == "__main__":
    run_main(main)
