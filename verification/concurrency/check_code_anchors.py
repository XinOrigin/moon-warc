#!/usr/bin/env python3
"""Checks that the MoonBit symbols and guards modeled by the concurrency
checkers still exist in the source tree.

Hard anchors are public API names, public enum variants, test-referenced
helpers, test-asserted error substrings, and WARC header literals.  Soft
anchors are private implementation names that may be renamed by refactors;
missing soft anchors are reported as warnings, not failures.

Run: python3 verification/concurrency/check_code_anchors.py
"""

from __future__ import annotations

from pathlib import Path
from typing import Dict, List, Tuple

ROOT = Path(__file__).resolve().parents[2]

HARD_ANCHORS: Dict[str, List[str]] = {
    "pipeline/wacz_remote.mbt": [
        "pub fn WaczRemoteSession::new",
        "pub fn WaczRemoteSession::next_step",
        "pub fn WaczRemoteSession::supply_range",
        "pub fn WaczRemoteSession::request_replay",
        "pub fn WaczRemoteSession::request_replay_entry",
        "pub fn WaczRemoteSession::cancel_pending_replay",
        "pub fn WaczRemoteSession::supply_replay_range",
        "pub fn simulate_remote_wacz_replay",
        "pub(all) struct RemoteSessionLimits",
        "max_cd_bytes",
        "max_manifest_bytes",
        "max_manifest_requests",
        "max_total_index_bytes",
        "max_replay_compressed_bytes",
        "max_replay_uncompressed_bytes",
        "max_http_gzip_bytes",
        "already in flight",
        "max_replay_compressed_bytes",
        "max_manifest_requests",
        "AwaitTail",
        "AwaitCd",
        "AwaitManifests",
        "FailedState",
        "NeedRanges",
        "IndexReady",
    ],
    "pipeline/segment.mbt": [
        "pub fn segment_record",
        "pub fn reassemble_segments",
        "InvalidSegmentSize",
        "MissingOriginRecord",
        "MissingSegmentNumber",
        "OutOfOrderSegment",
        "TotalLengthMismatch",
        "PayloadDigestMismatch",
        "WARC-Segment-Number",
        "WARC-Segment-Origin-ID",
        "WARC-Segment-Total-Length",
        "WARC-Truncated",
        "concurrent_to",
        "WARC-Payload-Digest",
        "WARC-Block-Digest",
    ],
    "gzip/gzip_stream.mbt": [
        "pub fn GzipMemberStream::new",
        "pub fn GzipMemberStream::reset",
        "pub fn GzipMemberStream::step",
        "pub fn GzipMemberStream::is_idle",
        "pub fn GzipMemberStream::bytes_consumed",
        "pub fn GzipMemberStream::current_member_offset",
        "pub fn GzipMemberStream::current_member_bytes",
        "NeedMoreInput",
        "OutputFull",
        "MemberEnd",
        "Failed",
        "compressed member limit",
        "max_compressed_bytes",
        "max_member_output_bytes",
    ],
    "zip/range_plan.mbt": [
        "pub fn ByteRange::new",
        "pub fn plan_tail_probe",
        "pub fn parse_remote_eocd",
        "pub fn parse_remote_central_directory",
        "pub fn plan_entry_fetch",
        "pub fn extract_from_lfh_window",
        "pub fn plan_lfh_header_probe",
        "pub fn parse_lfh_data_offset",
        "pub fn plan_store_member_range",
    ],
    "cmd/moon-warc/replay.mbt": [
        "async fn http_range_get",
        "async fn fetch_range_slice",
        "async fn fetch_remote_wacz_replay",
        "async fn cmd_replay",
        "fn parse_content_range_total",
        "fn resolve_redirect_url",
        "supply_range",
        "supply_replay_range",
        "request_replay",
        "while hops < 6",
        "while steps < 64",
    ],
    "cmd/moon-warc/batch.mbt": [
        "async fn collect_archives_in_dir",
        "async fn expand_inputs",
        "async fn is_batch_inputs",
    ],
    "cmd/moon-warc/io_fs.mbt": [
        "async fn stream_file",
        "async fn read_file_bytes",
        "async fn write_file_bytes",
        "async fn path_kind",
        "async fn list_dir",
    ],
    "cmd/moon-warc/io_js.mbt": [
        "async fn stream_file",
        "async fn read_file_bytes",
        "async fn write_file_bytes",
        "async fn path_kind",
        "async fn list_dir",
        "@async.pause",
    ],
    "cmd/moon-warc/main.mbt": [
        "async fn run_cli",
        "async fn main",
        "dispatch_replay",
    ],
}

SOFT_ANCHORS: Dict[str, List[str]] = {
    "pipeline/wacz_remote.mbt": [
        "pending_manifest_reqs",
        "pending_manifest_tags",
        "received_manifest_tags",
        "retried_manifest_tags",
        "remaining_manifests",
        "manifest_retry_round_counted",
        "planned_manifest_request_count",
        "planned_manifest_wire_bytes",
        "fetched_manifest_wire_bytes",
        "fetched_manifest_bytes",
        "pending_replay",
        "fail_session",
        "verify_and_build_index",
        "on_central_directory_ready",
        "queue_manifest_file_fetch",
        "add_manifest_request",
    ],
    "pipeline/segment.mbt": [
        "classify_seg_concurrent_requests",
        "verify_single_logical_payload_digest",
        "verify_reassembled_payload_digest",
        "verify_segment_content_length",
        "verify_segment_block_digest",
        "derive_continuation_id",
        "find_duplicate_segment_singleton",
        "cont_by_origin",
        "before_origin",
        "seen_record_ids",
        "origin_ids",
        "request_full_payloads",
        "head_response_ids",
        "connect_response_ids",
        "body_req_response_ids",
        "is_explicit_bodiless",
    ],
    "gzip/gzip_stream.mbt": [
        "HeaderFixed",
        "HeaderXlen",
        "HeaderExtra",
        "HeaderName",
        "HeaderComment",
        "HeaderCrc16",
        "Deflate",
        "Trailer",
        "Errored",
        "check_comp_limit",
        "check_comp_limit_with_trailer",
        "advance_after_fixed_header",
        "start_deflate",
        "member_compressed_bytes",
        "member_out_bytes",
        "member_start_offset",
        "stream_offset",
        "failed_err",
    ],
}

FORBIDDEN_IN_CLI = ["with_task_group", "TaskGroup", ".spawn("]


def check_file(rel: str, anchors: List[str]) -> Tuple[List[str], List[str]]:
    path = ROOT / rel
    if not path.exists():
        return anchors, []
    text = path.read_text(encoding="utf-8")
    missing = [anchor for anchor in anchors if anchor not in text]
    return missing, []


def run() -> Dict[str, object]:
    hard_missing: Dict[str, List[str]] = {}
    soft_missing: Dict[str, List[str]] = {}
    for rel, anchors in HARD_ANCHORS.items():
        path = ROOT / rel
        if not path.exists():
            hard_missing[rel] = ["<file missing>"]
            continue
        text = path.read_text(encoding="utf-8")
        missing = [a for a in anchors if a not in text]
        if missing:
            hard_missing[rel] = missing
    for rel, anchors in SOFT_ANCHORS.items():
        path = ROOT / rel
        if not path.exists():
            soft_missing[rel] = ["<file missing>"]
            continue
        text = path.read_text(encoding="utf-8")
        missing = [a for a in anchors if a not in text]
        if missing:
            soft_missing[rel] = missing

    cli_dir = ROOT / "cmd" / "moon-warc"
    forbidden_hits: List[str] = []
    for path in sorted(cli_dir.glob("*.mbt")):
        if path.name.endswith("_test.mbt") or path.name.endswith("_wbtest.mbt"):
            continue
        text = path.read_text(encoding="utf-8")
        for token in FORBIDDEN_IN_CLI:
            if token in text:
                forbidden_hits.append(f"{path.name}: {token}")

    return {
        "hard_files": len(HARD_ANCHORS),
        "hard_anchors": sum(len(v) for v in HARD_ANCHORS.values()),
        "hard_missing": hard_missing,
        "soft_anchors": sum(len(v) for v in SOFT_ANCHORS.values()),
        "soft_missing": soft_missing,
        "forbidden_hits": forbidden_hits,
    }


def main() -> int:
    result = run()
    hard_missing = result["hard_missing"]
    soft_missing = result["soft_missing"]
    forbidden_hits = result["forbidden_hits"]
    print("code anchors check:")
    print(
        f"  hard anchors: {result['hard_anchors']} across {result['hard_files']} files, "
        f"missing={sum(len(v) for v in hard_missing.values())}"
    )
    print(
        f"  soft anchors: {result['soft_anchors']}, "
        f"missing={sum(len(v) for v in soft_missing.values())}"
    )
    for rel, missing in hard_missing.items():
        print(f"  HARD MISSING {rel}: {missing}")
    for rel, missing in soft_missing.items():
        print(f"  soft missing {rel}: {missing}")
    if forbidden_hits:
        print(f"  FORBIDDEN task-spawn tokens in CLI: {forbidden_hits}")
    if hard_missing or forbidden_hits:
        print("code anchors check: FAIL")
        return 1
    print("code anchors check: PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
