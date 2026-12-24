#!/usr/bin/env bash
set -euo pipefail

RUN_INTEROP=0
for arg in "$@"; do
  case "$arg" in
    --interop) RUN_INTEROP=1 ;;
    *) echo "ERROR: unknown argument: $arg" >&2; exit 2 ;;
  esac
done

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

for req in cmd/main/main.mbt cmd/moon-warc/main.mbt examples/crawler_to_rag/main.mbt scripts/verify_oracle.py scripts/verify_cli.sh scripts/verify_interop.py fixtures/interop/MANIFEST.json docs/INTEROP.md docs/sample-timemachine.wacz docs/sample-cli.warc docs/sample-cli.warc.gz; do
  if [ ! -f "$req" ]; then
    echo "ERROR: required verification file missing: $req" >&2
    exit 1
  fi
done

echo "=== CLI Demo (native & js) ==="
moon run cmd/main --target native
moon run cmd/main --target js

echo "=== Example: crawler_to_rag (native & js) ==="
moon run examples/crawler_to_rag --target native
moon run examples/crawler_to_rag --target js

echo "=== CLI Smoke (native & js) ==="
bash scripts/verify_cli.sh

echo "=== Differential Oracle (Python) ==="
if [ -z "${PYTHON_BIN}" ]; then
  echo "ERROR: Python 3 interpreter not found (tried PYTHON, python3, python)" >&2
  exit 1
fi
"${PYTHON_BIN}" scripts/verify_oracle.py

if [ "${RUN_INTEROP}" -eq 1 ]; then
  echo "=== Real-World Interop Matrix (Python) ==="
  "${PYTHON_BIN}" scripts/verify_interop.py
fi

echo "=== Apache-2.0 4(d) Verbatim Notice & 0-Import Wasm Check ==="
"${PYTHON_BIN}" -c '
import pathlib, re
root_notice = pathlib.Path("NOTICE").read_text(encoding="utf-8")
m = re.search(r"BEGIN UPSTREAM `moonbitlang/core` NOTICE.*?={10,}\n(.*?)\n={10,}\nEND UPSTREAM", root_notice, re.S)
assert m, "Missing upstream core NOTICE block in NOTICE"
core_block = m.group(1).strip()
for req in ("International Digital Economy Academy", "The Go Authors", "Redistribution and use in source and binary forms", "THIS SOFTWARE IS PROVIDED"):
    assert req in core_block, f"Missing {req}"
assert pathlib.Path("docs/NOTICE").read_text(encoding="utf-8") == root_notice, "docs/NOTICE differs from root NOTICE"
assert pathlib.Path("docs/LICENSE").read_bytes() == pathlib.Path("LICENSE").read_bytes(), "docs/LICENSE differs from root LICENSE"
js_head = "\n".join(pathlib.Path("docs/moon_warc_web.js").read_text(encoding="utf-8").splitlines()[:220])
for line in core_block.splitlines():
    expected = (" * " + line.replace("*/", "* /")) if line else " *"
    assert expected in js_head, f"JS bundle header missing verbatim notice line: {expected!r}"
mod_ver = re.search(r"version\s*=\s*\"([^\"]+)\"", pathlib.Path("moon.mod").read_text(encoding="utf-8")).group(1)
idx_html = pathlib.Path("docs/index.html").read_text(encoding="utf-8")
assert f"moon-warc v{mod_ver}" in idx_html, f"docs/index.html missing moon-warc v{mod_ver}"
assert f"v{mod_ver}</span></h1>" in idx_html, f"docs/index.html <h1> missing v{mod_ver}"
'
node -e '
const fs = require("fs");
for (const p of ["docs/moon_warc_arena_gc.wasm", "docs/moon_warc_arena_wasm.wasm"]) {
  const m = new WebAssembly.Module(fs.readFileSync(p));
  const imps = WebAssembly.Module.imports(m);
  if (imps.length !== 0) { throw new Error(p + " has non-zero imports: " + JSON.stringify(imps)); }
}
'

echo "=== Package Archive Hygiene (moon package --list) ==="
PKG_LIST="$(mktemp)"
trap 'rm -f "$PKG_LIST"' EXIT
moon package --list 2>&1 | tr '\\' '/' | tr -d '\r' | sed 's|^\./||' >"$PKG_LIST"
cat "$PKG_LIST"
if grep -E '^(scripts/|fixtures/|_interop_probe_tmp/|web_demo/|_build/|target/|\.github/|docs/|PROJECT_PROPOSAL\.md|AI_USAGE\.md|SUBMISSION_CHECKLIST\.md|pkg-list\.txt$)|(\.DS_Store|\.tmp)$' "$PKG_LIST"; then
  echo "ERROR: non-package files leaked into moon package"
  exit 1
fi
rm -f "$PKG_LIST"
trap - EXIT

echo "=== ALL VERIFICATION GATES PASSED ==="
