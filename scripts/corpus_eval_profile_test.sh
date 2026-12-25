#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$repo_root"
tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT

printf '%s\n' '<body><p>Visible article &amp; text.</p><div hidden>Hidden navigation.</div></body>' >"$tmp_dir/page.html"
printf 'page-1\t%s\n' "$tmp_dir/page.html" >"$tmp_dir/manifest.tsv"

if moon run scripts/corpus_eval --target native -- \
  "$tmp_dir/manifest.tsv" "$tmp_dir/invalid.jsonl" typo \
  >"$tmp_dir/invalid.stdout" 2>"$tmp_dir/invalid.stderr"; then
  echo "unknown profile unexpectedly succeeded" >&2
  exit 1
fi
grep -F "unknown corpus_eval profile" "$tmp_dir/invalid.stderr" >/dev/null

if CORPUS_EVAL_PROFILE=typo moon run scripts/corpus_eval --target native -- \
  "$tmp_dir/manifest.tsv" "$tmp_dir/invalid-env.jsonl" \
  >"$tmp_dir/invalid-env.stdout" 2>"$tmp_dir/invalid-env.stderr"; then
  echo "unknown environment profile unexpectedly succeeded" >&2
  exit 1
fi
grep -F "unknown corpus_eval profile" "$tmp_dir/invalid-env.stderr" >/dev/null

for profile in basic off structural link_density; do
  moon run scripts/corpus_eval --target native -- \
    "$tmp_dir/manifest.tsv" "$tmp_dir/$profile.jsonl" "$profile" \
    >"$tmp_dir/$profile.stdout" 2>"$tmp_dir/$profile.stderr"
  PROFILE="$profile" python3 - "$tmp_dir/$profile.jsonl" <<'PY'
import json
import os
import sys

with open(sys.argv[1], encoding="utf-8") as f:
    row = json.loads(f.readline())
assert row["cleaning"] == os.environ["PROFILE"]
assert "Visible article & text." in row["text"]
if os.environ["PROFILE"] in ("basic", "off"):
    assert "Hidden navigation." in row["text"]
else:
    assert "Hidden navigation." not in row["text"]
PY
done
