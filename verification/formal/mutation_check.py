"""Mutation self-test: proves each model checker catches deliberate bugs.

Each mutation injects a realistic off-by-one / missing-check defect into a
model function, runs the corresponding checker, and asserts that it fails
with a concrete counterexample.  This demonstrates the counterexample-search
capability of the suite (a checker that never fails would be worthless).

Run `python3 verification/formal/mutation_check.py`.
"""

from __future__ import annotations

import sys

from checklib import Checker
import cdxj_model
import inflate_model
import wacz_model
import zip_range_model


def expect_failure(name: str, check_fn) -> bool:
    chk = Checker(name)
    try:
        check_fn(chk)
    except AssertionError as exc:
        msg = str(exc).splitlines()[0]
        print(f"CAUGHT {name}: {msg[:180]}")
        return True
    print(f"MISSED {name}: checker passed despite injected bug", file=sys.stderr)
    return False


def mutate_inflate_distance() -> bool:
    orig = inflate_model.inflate_huffman_block

    def buggy(br, lit_tbl, dist_tbl, out, max_output):
        while True:
            sym = inflate_model.decode_huffman(br, lit_tbl)
            if sym < 256:
                if max_output >= 0 and max_output - out.len < 1:
                    raise inflate_model.GzipError(
                        "LimitExceeded", "decompressed stream exceeds max_output_bytes limit"
                    )
                out.push_byte(sym, max_output)
            elif sym == 256:
                return
            else:
                l_idx = sym - 257
                if l_idx < 0 or l_idx >= 29:
                    raise inflate_model.GzipError(
                        "InvalidDeflateStream", f"invalid literal/length symbol {sym}"
                    )
                extra_l = br.read_bits(inflate_model.LEN_EXTRA[l_idx])
                match_len = inflate_model.LEN_BASE[l_idx] + extra_l
                d_sym = inflate_model.decode_huffman(br, dist_tbl)
                if d_sym < 0 or d_sym >= 30:
                    raise inflate_model.GzipError(
                        "InvalidDeflateStream", f"invalid distance symbol {d_sym}"
                    )
                extra_d = br.read_bits(inflate_model.DIST_EXTRA[d_sym])
                dist = inflate_model.DIST_BASE[d_sym] + extra_d
                # BUG: off-by-one allows dist == out.len + 1.
                if dist <= 0 or dist > out.len + 1:
                    raise inflate_model.GzipError(
                        "InvalidDeflateStream", "DEFLATE match distance exceeds output history"
                    )
                if max_output >= 0 and max_output - out.len < match_len:
                    raise inflate_model.GzipError(
                        "LimitExceeded", "decompressed stream exceeds max_output_bytes limit"
                    )
                out.copy_match(dist, match_len, max_output)

    inflate_model.inflate_huffman_block = buggy
    try:
        return expect_failure("inflate-distance-off-by-one", inflate_model.check_structured)
    finally:
        inflate_model.inflate_huffman_block = orig


def mutate_inflate_limit() -> bool:
    orig_fn = inflate_model.inflate_huffman_block
    orig_inv = inflate_model.ByteSink._invariants

    def buggy(br, lit_tbl, dist_tbl, out, max_output):
        while True:
            sym = inflate_model.decode_huffman(br, lit_tbl)
            if sym < 256:
                # BUG: allows one byte past max_output.
                if max_output >= 0 and max_output - out.len < 0:
                    raise inflate_model.GzipError(
                        "LimitExceeded", "decompressed stream exceeds max_output_bytes limit"
                    )
                out.push_byte(sym, max_output)
            elif sym == 256:
                return
            else:
                l_idx = sym - 257
                if l_idx < 0 or l_idx >= 29:
                    raise inflate_model.GzipError(
                        "InvalidDeflateStream", f"invalid literal/length symbol {sym}"
                    )
                extra_l = br.read_bits(inflate_model.LEN_EXTRA[l_idx])
                match_len = inflate_model.LEN_BASE[l_idx] + extra_l
                d_sym = inflate_model.decode_huffman(br, dist_tbl)
                if d_sym < 0 or d_sym >= 30:
                    raise inflate_model.GzipError(
                        "InvalidDeflateStream", f"invalid distance symbol {d_sym}"
                    )
                extra_d = br.read_bits(inflate_model.DIST_EXTRA[d_sym])
                dist = inflate_model.DIST_BASE[d_sym] + extra_d
                if dist <= 0 or dist > out.len:
                    raise inflate_model.GzipError(
                        "InvalidDeflateStream", "DEFLATE match distance exceeds output history"
                    )
                if max_output >= 0 and max_output - out.len < match_len:
                    raise inflate_model.GzipError(
                        "LimitExceeded", "decompressed stream exceeds max_output_bytes limit"
                    )
                out.copy_match(dist, match_len, max_output)

    def no_limit_invariant(self, max_output):
        if len(self.buf) < self.len:
            raise inflate_model.InvariantViolation("sink buffer shorter than logical length")

    inflate_model.inflate_huffman_block = buggy
    inflate_model.ByteSink._invariants = no_limit_invariant
    try:
        return expect_failure("inflate-max-output-off-by-one", inflate_model.check_structured)
    finally:
        inflate_model.inflate_huffman_block = orig_fn
        inflate_model.ByteSink._invariants = orig_inv


def mutate_zip_tail() -> bool:
    orig = zip_range_model.plan_tail_probe

    def buggy(total_size, tail_bytes=65664):
        if total_size < 22 or tail_bytes < 22:
            return None
        # BUG: no max(0, ...) clamp.
        start = total_size - tail_bytes
        return zip_range_model.byte_range_new(start, total_size - 1)

    zip_range_model.plan_tail_probe = buggy
    try:
        return expect_failure("zip-tail-probe-negative-start", zip_range_model.check_tail_probe)
    finally:
        zip_range_model.plan_tail_probe = orig


def mutate_zip_entry_fetch() -> bool:
    orig = zip_range_model.plan_entry_fetch

    def buggy(lfh_offset, name_len, extra_len, compressed_size, total_size,
              lfh_extra_slack=256, cd_offset=-1):
        if lfh_offset < 0 or total_size <= lfh_offset:
            return None
        if lfh_extra_slack < 0 or compressed_size < 0 or extra_len < 0:
            return None
        # BUG: ignores cd_offset when computing max_end.
        max_end = total_size - 1
        if max_end < lfh_offset:
            return None
        avail = max_end - lfh_offset
        base_span = 30 + name_len + extra_len
        core_span = zip_range_model.checked_add_nonneg(base_span, compressed_size)
        if core_span is None:
            core_span = zip_range_model.I64_MAX
        span = zip_range_model.checked_add_nonneg(core_span, lfh_extra_slack)
        if span is None:
            span = zip_range_model.I64_MAX
        end_inclusive = max_end if span - 1 > avail else lfh_offset + (span - 1)
        return zip_range_model.byte_range_new(lfh_offset, end_inclusive)

    zip_range_model.plan_entry_fetch = buggy
    try:
        return expect_failure("zip-entry-fetch-ignores-cd", zip_range_model.check_plan_entry_fetch)
    finally:
        zip_range_model.plan_entry_fetch = orig


def mutate_zip_store_member() -> bool:
    orig = zip_range_model.plan_store_member_range

    def buggy(method, lfh_offset, name_len, compressed_size, entry_data_offset,
              verified_data_offset, member_offset, member_length, cd_offset=-1):
        if method != 0:
            return None
        if (verified_data_offset < 0 or compressed_size < 0 or member_offset < 0
                or member_length <= 0 or member_offset > compressed_size
                or member_length > compressed_size - member_offset + 1):  # BUG
            return None
        if not zip_range_model.validate_data_offset_bounds(
            lfh_offset, name_len, entry_data_offset, compressed_size,
            verified_data_offset, cd_offset,
        ):
            return None
        start = zip_range_model.checked_add_nonneg(verified_data_offset, member_offset)
        if start is None:
            return None
        end_inclusive = zip_range_model.checked_add_nonneg(start, member_length - 1)
        if end_inclusive is None:
            return None
        return zip_range_model.byte_range_new(start, end_inclusive)

    zip_range_model.plan_store_member_range = buggy
    try:
        return expect_failure("zip-store-member-off-by-one", zip_range_model.check_store_member_range)
    finally:
        zip_range_model.plan_store_member_range = orig


def mutate_cdxj_leap() -> bool:
    orig = cdxj_model.is_leap_year

    def buggy(year):
        return year % 4 == 0  # BUG: ignores century rule

    cdxj_model.is_leap_year = buggy
    try:
        return expect_failure("cdxj-leap-year-century", cdxj_model.check_timestamps)
    finally:
        cdxj_model.is_leap_year = orig


def mutate_cdxj_closest_tie() -> bool:
    orig = cdxj_model.lookup_closest

    def buggy(entries, key, target_timestamp):
        matches = cdxj_model.lookup_exact(entries, key)
        if not matches:
            return None
        target_sec = cdxj_model.timestamp_to_epoch_seconds(target_timestamp.strip())
        if target_sec is None:
            return matches[0]
        best = matches[0]
        best_epoch = cdxj_model.timestamp_to_epoch_seconds(best["timestamp"])
        best_diff = cdxj_model.I64_MAX if best_epoch is None else abs(best_epoch - target_sec)
        for i in range(1, len(matches)):
            cand = matches[i]
            cand_epoch = cdxj_model.timestamp_to_epoch_seconds(cand["timestamp"])
            diff = cdxj_model.I64_MAX if cand_epoch is None else abs(cand_epoch - target_sec)
            if diff <= best_diff:  # BUG: tie picks the later entry
                best = cand
                best_diff = diff
        return best

    cdxj_model.lookup_closest = buggy
    try:
        return expect_failure("cdxj-closest-tie-later", cdxj_model.check_lookup)
    finally:
        cdxj_model.lookup_closest = orig


def mutate_wacz_unlisted() -> bool:
    orig_add = wacz_model.WaczModel.add_zip_entry
    orig_finalize = wacz_model.WaczModel.finalize

    def buggy_add(self, name, method, comp_size, uncomp_size):
        self.zip_entries.append((name, method, comp_size, uncomp_size))
        return True  # BUG: never rejects unlisted entries

    def buggy_finalize(self):
        # BUG: skips the unlisted-entry sweep.
        if not self.archive_paths:
            return self._fail("WACZ datapackage has no archive/ resources")
        if not self.index_paths or not self.index_texts:
            return self._fail("WACZ datapackage has no valid CDX/CDXJ index resources")
        if not self.has_pages_jsonl:
            return self._fail("WACZ datapackage missing required pages/pages.jsonl resource")
        return True

    wacz_model.WaczModel.add_zip_entry = buggy_add
    wacz_model.WaczModel.finalize = buggy_finalize
    try:
        return expect_failure("wacz-unlisted-zip-smuggling", wacz_model.check_zip_sequences)
    finally:
        wacz_model.WaczModel.add_zip_entry = orig_add
        wacz_model.WaczModel.finalize = orig_finalize


def mutate_wacz_path() -> bool:
    orig = wacz_model.is_safe_wacz_resource_path

    def buggy(path):
        if not path or path.startswith("/") or path.endswith("/"):
            return False
        if len(path) >= 2 and path[0].isascii() and path[0].isalpha() and path[1] == ":":
            return False
        for ch in path:
            c = ord(ch)
            if c < 32 or c == 127 or (128 <= c <= 159) or c == 92:
                return False
        return True  # BUG: allows "." and ".." segments

    wacz_model.is_safe_wacz_resource_path = buggy
    try:
        return expect_failure("wacz-path-dotdot", wacz_model.check_path_predicates)
    finally:
        wacz_model.is_safe_wacz_resource_path = orig


def mutate_wacz_status() -> bool:
    orig = wacz_model.cdxj_status_valid

    def buggy(value):
        return True  # BUG: accepts negative/overflowing status

    wacz_model.cdxj_status_valid = buggy
    try:
        return expect_failure("wacz-status-always-valid", wacz_model.check_scalar_helpers)
    finally:
        wacz_model.cdxj_status_valid = orig


def main() -> int:
    results = [
        mutate_inflate_distance(),
        mutate_inflate_limit(),
        mutate_zip_tail(),
        mutate_zip_entry_fetch(),
        mutate_zip_store_member(),
        mutate_cdxj_leap(),
        mutate_cdxj_closest_tie(),
        mutate_wacz_unlisted(),
        mutate_wacz_path(),
        mutate_wacz_status(),
    ]
    if all(results):
        print(f"PASS mutations: {len(results)}/{len(results)} injected bugs caught with counterexamples")
        return 0
    print(f"FAIL mutations: {sum(results)}/{len(results)} caught", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
