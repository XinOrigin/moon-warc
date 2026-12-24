#!/usr/bin/env bash
# Deterministic, offline model-checking suite for moon-warc core algorithms.
# Usage: bash verification/formal/run.sh [--full]
#   --full  also sweeps all 3-byte DEFLATE block-header inputs (~4s extra)
set -euo pipefail
cd "$(dirname "$0")"
export PYTHONDONTWRITEBYTECODE=1

PY="${PYTHON:-python3}"
if ! command -v "$PY" >/dev/null 2>&1; then
  echo "error: python3 not found (set PYTHON=...)" >&2
  exit 1
fi

FULL=()
if [[ "${1:-}" == "--full" ]]; then
  FULL=(--full)
fi

echo "== moon-warc formal verification (python: $("$PY" --version 2>&1)) =="
"$PY" inflate_model.py "${FULL[@]}"
"$PY" zip_range_model.py
"$PY" cdxj_model.py
"$PY" wacz_model.py
"$PY" mutation_check.py
if command -v z3 >/dev/null 2>&1; then
  "$PY" zip_range_smt.py
else
  echo "SKIP zip-range-smt: z3 CLI not found (bounded Python model still runs)"
fi
echo "== all checks passed =="
