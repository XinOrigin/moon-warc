#!/usr/bin/env python3
"""Runs every concurrency model checker under verification/concurrency/.

Deterministic, stdlib-only, seconds-level.  Exit code 0 iff all checks pass.

Run: python3 verification/concurrency/check_all.py
"""

from __future__ import annotations

import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

import check_code_anchors
import check_gzip_stream
import check_segment_reassembly
import check_wacz_remote


def main() -> int:
    start = time.monotonic()
    failures = []
    print("== concurrency model checks ==")
    for name, module in (
        ("wacz_remote_session", check_wacz_remote),
        ("segment_reassembly", check_segment_reassembly),
        ("gzip_stream", check_gzip_stream),
        ("code_anchors", check_code_anchors),
    ):
        try:
            rc = module.main()
            if rc != 0:
                failures.append((name, f"exit code {rc}"))
        except Exception as exc:  # noqa: BLE001 - report every checker failure
            failures.append((name, f"{type(exc).__name__}: {exc}"))
            print(f"[FAIL] {name}: {type(exc).__name__}: {exc}")
    elapsed = time.monotonic() - start
    if failures:
        print(f"FAILED: {len(failures)} checker(s) failed in {elapsed:.3f}s")
        return 1
    print(f"ALL CONCURRENCY MODEL CHECKS PASSED in {elapsed:.3f}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
