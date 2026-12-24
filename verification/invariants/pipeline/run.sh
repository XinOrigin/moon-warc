#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
export PYTHONDONTWRITEBYTECODE=1

python3 validate_model.py
python3 segment_model.py
python3 wacz_model.py
python3 corpus_model.py
python3 cli_model.py
python3 smt_proofs.py
python3 check_code_anchors.py
