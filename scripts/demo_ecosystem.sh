#!/usr/bin/env bash
# End-to-end downstream demo for moon-warc: CLI + examples/corpus_to_jsonl + crawler_to_rag.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! command -v moon >/dev/null 2>&1; then
  for cand in "${MOON_HOME:-}/bin" "${HOME}/.moon/bin"; do
    if [ -x "${cand}/moon" ]; then
      export PATH="${cand}:$PATH"
      break
    fi
  done
fi

TMPDIR="$(mktemp -d)"
trap 'rm -rf "$TMPDIR"' EXIT

echo "==> 1/6 inspect docs/sample-cli.warc.gz"
moon run cmd/moon-warc --target native -- inspect docs/sample-cli.warc.gz

echo
echo "==> 2/6 validate docs/sample-cli.warc.gz --json"
moon run cmd/moon-warc --target native -- validate docs/sample-cli.warc.gz --json

echo
echo "==> 3/6 pack docs/sample-cli.warc.gz -> WACZ 1.1.1 + verify"
moon run cmd/moon-warc --target native -- pack docs/sample-cli.warc.gz \
  -o "$TMPDIR/sample-cli.wacz" \
  --title "moon-warc Ecosystem Demo" \
  --url "https://example.org/moonbit/warc.html" \
  --date "2026-12-24T00:00:02Z" --json
moon run cmd/moon-warc --target native -- verify "$TMPDIR/sample-cli.wacz" --json

echo
echo "==> 4/6 clean docs/sample-cli.warc.gz -> FineWeb-style JSONL"
moon run cmd/moon-warc --target native -- clean docs/sample-cli.warc.gz \
  -o "$TMPDIR/sample-cli.jsonl" --json
python3 - "$TMPDIR/sample-cli.jsonl" <<'PY'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()]
print(f"JSONL_OK lines={len(rows)} urls={[r['url'] for r in rows]}")
PY

echo
echo "==> 5/6 examples/corpus_to_jsonl (native)"
moon run examples/corpus_to_jsonl --target native > "$TMPDIR/corpus.jsonl" 2> "$TMPDIR/corpus.err"
cat "$TMPDIR/corpus.err"
python3 - "$TMPDIR/corpus.jsonl" <<'PY'
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()]
print(f"CORPUS_JSONL_OK lines={len(rows)} languages={[r['language'] for r in rows]}")
PY

echo
echo "==> 6/6 examples/crawler_to_rag (native)"
moon run examples/crawler_to_rag --target native > "$TMPDIR/crawler_to_rag.out"
grep -E "^(Captured:|WACZ 1.1.1|WACZ binary|Remote HTTP 206 replay:|Corpus pipeline:)" "$TMPDIR/crawler_to_rag.out"

echo
echo "ECOSYSTEM_DEMO_OK"
