#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

export PYTHONDONTWRITEBYTECODE=1

if command -v python3 >/dev/null 2>&1; then
  echo "python3: $(python3 --version 2>&1)"
else
  echo "python3 not found" >&2
  exit 1
fi

if command -v z3 >/dev/null 2>&1; then
  echo "z3: $(z3 --version 2>&1)"
else
  echo "z3: not found (SMT-LIB checks will be reported as SKIP)"
fi

models=(
  header_model.py
  digest_model.py
  surt_model.py
  cdxj_model.py
  http_payload_model.py
  codec_model.py
  gzip_model.py
  zip_model.py
)

for model in "${models[@]}"; do
  echo
  echo "==== ${model} ===="
  python3 "${model}"
done

echo
echo "All core invariant models completed."
