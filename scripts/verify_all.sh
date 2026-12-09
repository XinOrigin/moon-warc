#!/usr/bin/env bash
set -euo pipefail

PYTHON_BIN=""
for py_cand in "${PYTHON:-}" python3 python; do
  if [ -n "${py_cand}" ] && command -v "${py_cand}" >/dev/null 2>&1 \
    && "${py_cand}" -c 'import sys; sys.exit(0 if sys.version_info[0] >= 3 else 1)' >/dev/null 2>&1; then
    PYTHON_BIN="${py_cand}"
    break
  fi
done

if ! command -v moon >/dev/null 2>&1; then
  REAL_HOME="${HOME}"
  if [ -n "${PYTHON_BIN}" ]; then
    REAL_HOME="$("${PYTHON_BIN}" -c 'import os,pwd; print(pwd.getpwuid(os.getuid()).pw_dir)' 2>/dev/null || echo "${HOME}")"
  fi
  for cand in "${MOON_HOME:-}/bin" "${HOME}/.moon/bin" "${REAL_HOME}/.moon/bin"; do
    if [ -x "${cand}/moon" ]; then
      export PATH="${cand}:$PATH"
      break
    fi
  done
fi

echo "=== Toolchain ==="
moon version --all

echo "=== Format Check ==="
moon fmt --check

echo "=== Interface Freshness (moon info) ==="
moon info
git diff --exit-code -- '*.mbti'
if [ -n "$(git ls-files --others --exclude-standard -- '*.mbti')" ]; then
  echo "ERROR: untracked .mbti files found; commit regenerated interfaces first."
  exit 1
fi

echo "=== Strict Check (--warn-list '@a' --target all) ==="
moon check --warn-list '@a' --target all

echo "=== Strict Tests (--warn-list '@a' --target all: wasm, wasm-gc, js, native) ==="
moon test --warn-list '@a' --target all

if [ -f cmd/main/main.mbt ]; then
  echo "=== CLI Demo (native & js) ==="
  moon run cmd/main --target native
  moon run cmd/main --target js
fi

if [ -f examples/crawler_to_rag/main.mbt ]; then
  echo "=== Example: crawler_to_rag (native & js) ==="
  moon run examples/crawler_to_rag --target native
  moon run examples/crawler_to_rag --target js
fi

if [ -f scripts/verify_oracle.py ]; then
  echo "=== Differential Oracle (Python) ==="
  if [ -z "${PYTHON_BIN}" ]; then
    echo "ERROR: Python 3 interpreter not found (tried PYTHON, python3, python)" >&2
    exit 1
  fi
  "${PYTHON_BIN}" scripts/verify_oracle.py
fi

echo "=== Apache-2.0 4(d) & BSD Upstream Notice Attribution Check ==="
for nf in NOTICE docs/NOTICE docs/moon_warc_web.js; do
  for needle in \
    "International Digital Economy Academy" \
    "The Go Authors" \
    "Redistribution and use in source and binary forms" \
    "THIS SOFTWARE IS PROVIDED"; do
    if ! grep -q "$needle" "$nf"; then
      echo "ERROR: missing upstream notice ($needle) in $nf"
      exit 1
    fi
  done
done
test -f docs/LICENSE

echo "=== Package Archive Hygiene (moon package --list) ==="
trap 'rm -f pkg-list.txt' EXIT
moon package --list 2>&1 | tr '\\' '/' | tr -d '\r' | sed 's|^\./||' >pkg-list.txt
cat pkg-list.txt
if grep -E '^(scripts/|web_demo/|_build/|target/|\.github/|docs/|PROJECT_PROPOSAL\.md|AI_USAGE\.md|SUBMISSION_CHECKLIST\.md|pkg-list\.txt$)|(\.DS_Store|\.tmp)$' pkg-list.txt; then
  echo "ERROR: non-package files leaked into moon package"
  exit 1
fi
rm -f pkg-list.txt
trap - EXIT

echo "=== ALL VERIFICATION GATES PASSED ==="
