#!/usr/bin/env bash
# Build moon-warc WACZ samples and serve the ReplayWeb.page embed demo locally.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PORT="${PORT:-8000}"
CC_URL="https://data.commoncrawl.org/crawl-data/CC-MAIN-2025-38/segments/1757047532641.17/robotstxt/CC-MAIN-20250905112101-20250905142101-00000.warc.gz"

if ! command -v moon >/dev/null 2>&1; then
  for cand in "${MOON_HOME:-}/bin" "${HOME}/.moon/bin"; do
    if [ -x "${cand}/moon" ]; then
      export PATH="${cand}:$PATH"
      break
    fi
  done
fi

echo "==> Packing docs/sample-cli.warc.gz -> examples/replayweb/sample-cli.wacz"
moon run cmd/moon-warc --target native -- pack docs/sample-cli.warc.gz \
  -o examples/replayweb/sample-cli.wacz \
  --title "moon-warc CLI Sample" \
  --url "https://example.org/moonbit/warc.html" \
  --date "2026-12-24T00:00:02Z" >/dev/null
moon run cmd/moon-warc --target native -- verify examples/replayweb/sample-cli.wacz --json

if [ "${SKIP_CC:-0}" != "1" ]; then
  TMP_CC="$(mktemp -d)"
  trap 'rm -rf "$TMP_CC"' EXIT
  echo "==> Downloading real Common Crawl CC-MAIN-2025-38 robotstxt segment (~1.9 MB)"
  curl -fsSL -o "$TMP_CC/cc-robotstxt.warc.gz" "$CC_URL"
  echo "==> Packing real CC segment -> examples/replayweb/cc-robotstxt.wacz"
  moon run cmd/moon-warc --target native -- pack "$TMP_CC/cc-robotstxt.warc.gz" \
    -o examples/replayweb/cc-robotstxt.wacz \
    --title "Common Crawl CC-MAIN-2025-38 robotstxt sample" \
    --url "https://hmw.ag/robots.txt" \
    --date "2025-09-05T11:21:54Z" >/dev/null
  moon run cmd/moon-warc --target native -- verify examples/replayweb/cc-robotstxt.wacz --json
fi

echo
echo "Open one of these URLs (Ctrl-C stops the server):"
echo "  http://127.0.0.1:${PORT}/examples/replayweb/"
echo "  http://127.0.0.1:${PORT}/docs/replayweb.html"
echo
exec python3 -m http.server "$PORT" --bind 127.0.0.1
