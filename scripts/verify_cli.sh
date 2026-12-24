#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! command -v moon >/dev/null 2>&1; then
  REAL_HOME="${HOME}"
  for cand in "${MOON_HOME:-}/bin" "${HOME}/.moon/bin" "${REAL_HOME}/.moon/bin"; do
    if [ -x "${cand}/moon" ]; then
      export PATH="${cand}:$PATH"
      break
    fi
  done
fi

if ! command -v moon >/dev/null 2>&1; then
  echo "ERROR: moon not found in PATH" >&2
  exit 1
fi

PYTHON_BIN=""
for py_cand in "${PYTHON:-}" python3 python; do
  if [ -n "${py_cand}" ] && command -v "${py_cand}" >/dev/null 2>&1 \
    && "${py_cand}" -c 'import sys; sys.exit(0 if sys.version_info[0] >= 3 else 1)' >/dev/null 2>&1; then
    PYTHON_BIN="${py_cand}"
    break
  fi
done
if [ -z "${PYTHON_BIN}" ]; then
  echo "ERROR: Python 3 interpreter not found (tried PYTHON, python3, python)" >&2
  exit 1
fi

TMPDIR="$(mktemp -d)"
export TMPDIR
trap 'rm -rf "$TMPDIR"' EXIT

run_cli() {
  local target="$1"
  shift
  moon run cmd/moon-warc --target "$target" -- "$@"
}

json_check() {
  local expr="$1"
  "${PYTHON_BIN}" -c 'import json, sys
d = json.load(sys.stdin)
assert eval(sys.argv[1]), sys.argv[1]' "$expr"
}

run_capture() {
  local target="$1"
  shift
  set +e
  OUT="$(run_cli "$target" "$@" 2>"$TMPDIR/stderr.txt")"
  CODE=$?
  set -e
  ERR="$(cat "$TMPDIR/stderr.txt")"
}

expect_code() {
  local expected="$1"
  local target="$2"
  shift 2
  run_capture "$target" "$@"
  if [ "$CODE" -ne "$expected" ]; then
    echo "ERROR: expected exit $expected, got $CODE for: $*" >&2
    echo "--- stdout ---" >&2
    printf '%s\n' "$OUT" >&2
    echo "--- stderr ---" >&2
    printf '%s\n' "$ERR" >&2
    exit 1
  fi
}

"${PYTHON_BIN}" - <<'PY'
import base64, hashlib, pathlib

def b32_sha1(data: bytes) -> str:
    return "sha1:" + base64.b32encode(hashlib.sha1(data).digest()).decode("ascii")

def record(headers, payload: bytes) -> bytes:
    lines = ["WARC/1.1"]
    for k, v in headers:
        lines.append(f"{k}: {v}")
    head = ("\r\n".join(lines) + "\r\n\r\n").encode("utf-8")
    return head + payload + b"\r\n\r\n"

raw_body = b"5\r\nhello\r\n0\r\n\r\n"
chunked_payload = (
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n"
    b"Transfer-Encoding: chunked\r\n\r\n" + raw_body
)
chunked = record([
    ("WARC-Type", "response"),
    ("WARC-Record-ID", "<urn:uuid:cli-smoke-chunked>"),
    ("WARC-Date", "2026-12-24T00:00:00Z"),
    ("WARC-Target-URI", "https://example.org/chunked"),
    ("Content-Type", "application/http; msgtype=response"),
    ("Content-Length", str(len(chunked_payload))),
    ("WARC-Block-Digest", b32_sha1(chunked_payload)),
    ("WARC-Payload-Digest", b32_sha1(raw_body)),
], chunked_payload)
import os
tmp = os.environ["TMPDIR"]
pathlib.Path(tmp, "raw-chunked.warc").write_bytes(chunked)

bad_payload = (
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n"
    b"Content-Length: 5\r\n\r\nhello"
)
bad = record([
    ("WARC-Type", "response"),
    ("WARC-Record-ID", "<urn:uuid:cli-smoke-bad>"),
    ("WARC-Date", "2026-12-24T00:00:00Z"),
    ("WARC-Target-URI", "https://example.org/bad"),
    ("Content-Type", "application/http; msgtype=response"),
    ("Content-Length", str(len(bad_payload))),
    ("WARC-Block-Digest", b32_sha1(bad_payload)),
    ("WARC-Payload-Digest", b32_sha1(b"world")),
], bad_payload)
pathlib.Path(tmp, "bad-digest.warc").write_bytes(bad)

sample = pathlib.Path("docs/sample-cli.warc").read_bytes()
pathlib.Path(tmp, "truncated.warc").write_bytes(sample[:-20])
sample_gz = pathlib.Path("docs/sample-cli.warc.gz").read_bytes()
pathlib.Path(tmp, "truncated.warc.gz").write_bytes(sample_gz[:-20])
pathlib.Path(tmp, "big.warc.gz").write_bytes(sample_gz * 100)
pathlib.Path(tmp, "unknown.bin").write_bytes(b"not a warc archive\n")
PY

for target in native js; do
  echo "=== CLI smoke ($target) ==="

  run_capture "$target" --version
  [ "$CODE" -eq 0 ] || { echo "ERROR: --version exit $CODE" >&2; exit 1; }
  printf '%s\n' "$OUT" | grep -q '^moon-warc ' || {
    echo "ERROR: unexpected --version output: $OUT" >&2
    exit 1
  }

  run_capture "$target" --help
  [ "$CODE" -eq 0 ] || { echo "ERROR: --help exit $CODE" >&2; exit 1; }
  for cmd in inspect validate index pack verify clean; do
    printf '%s\n' "$OUT" | grep -q "$cmd" || {
      echo "ERROR: --help missing command $cmd" >&2
      exit 1
    }
  done

  run_capture "$target" inspect docs/sample-cli.warc --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: inspect warc exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["format"] == "warc" and d["records"] == 4 and d["types"]["response"] == 2 and d["offsets"]["first"] == 0 and d["offsets"]["last"] == 1811'

  run_capture "$target" inspect docs/sample-cli.warc.gz --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: inspect warc.gz exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["format"] == "warc.gz" and d["records"] == 4 and d["offsets"]["first"] == 0 and d["offsets"]["last"] == 1199 and d["offsets"]["total_record_bytes"] == 1615'

  run_capture "$target" inspect docs/sample-timemachine.wacz --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: inspect wacz exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["format"] == "wacz" and d["records"] == 5 and d["wacz"]["wacz_version"] == "1.1.1" and d["wacz"]["range_verified_records"] == 4'

  run_capture "$target" inspect "$TMPDIR/big.warc.gz" --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: inspect big warc.gz exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["format"] == "warc.gz" and d["records"] == 400 and d["types"]["response"] == 200 and d["size_bytes"] == 161500 and d["offsets"]["last"] == 161084'

  run_capture "$target" validate docs/sample-cli.warc --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: validate warc exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is True and d["error_count"] == 0 and d["mode"] == "strict"'

  run_capture "$target" validate docs/sample-cli.warc.gz --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: validate warc.gz exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is True and d["record_count"] == 4'

  run_capture "$target" validate docs/sample-timemachine.wacz --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: validate wacz exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is True and d["wacz_verified"] is True and d["wacz_version"] == "1.1.1"'

  run_capture "$target" validate "$TMPDIR/bad-digest.warc" --json
  [ "$CODE" -eq 1 ] || { echo "ERROR: invalid validate exit $CODE (expected 1)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is False and d["error_count"] >= 1 and d["diagnostics"][0]["code"] == "PAYLOAD_DIGEST_MISMATCH"'

  run_capture "$target" validate "$TMPDIR/raw-chunked.warc" --strict --json
  [ "$CODE" -eq 1 ] || { echo "ERROR: strict raw-chunked exit $CODE (expected 1)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is False and d["mode"] == "strict"'

  run_capture "$target" validate "$TMPDIR/raw-chunked.warc" --compat --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: compat raw-chunked exit $CODE (expected 0)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is True and d["mode"] == "compat" and d["warning_count"] == 1 and d["diagnostics"][0]["code"] == "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"'

  run_capture "$target" validate "$TMPDIR/truncated.warc" --strict --json
  [ "$CODE" -eq 1 ] || { echo "ERROR: strict truncated exit $CODE (expected 1)" >&2; exit 1; }

  run_capture "$target" validate "$TMPDIR/truncated.warc" --compat --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: compat truncated exit $CODE (expected 0)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is True and d["record_count"] == 3 and d["diagnostics"][0]["code"] == "TRUNCATED_ARCHIVE"'

  run_capture "$target" validate "$TMPDIR/truncated.warc.gz" --strict --json
  [ "$CODE" -eq 1 ] || { echo "ERROR: strict truncated gz exit $CODE (expected 1)" >&2; exit 1; }

  run_capture "$target" validate "$TMPDIR/truncated.warc.gz" --compat --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: compat truncated gz exit $CODE (expected 0)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is True and d["record_count"] == 3 and d["diagnostics"][0]["code"] == "TRUNCATED_ARCHIVE"'

  run_capture "$target" index docs/sample-cli.warc --format cdxj
  [ "$CODE" -eq 0 ] || { echo "ERROR: index cdxj exit $CODE" >&2; exit 1; }
  printf '%s\n' "$OUT" | grep -q 'org,example)/moonbit/warc.html' || {
    echo "ERROR: cdxj output missing SURT line" >&2
    exit 1
  }

  run_capture "$target" index docs/sample-cli.warc --format cdx11
  [ "$CODE" -eq 0 ] || { echo "ERROR: index cdx11 exit $CODE" >&2; exit 1; }
  printf '%s\n' "$OUT" | grep -q '^ CDX N b a m s k r M S V g$' || {
    echo "ERROR: cdx11 output missing header" >&2
    exit 1
  }

  run_capture "$target" index docs/sample-cli.warc.gz --format cdxj -o "$TMPDIR/$target.cdxj"
  [ "$CODE" -eq 0 ] || { echo "ERROR: index -o exit $CODE" >&2; exit 1; }
  [ -s "$TMPDIR/$target.cdxj" ] || { echo "ERROR: index -o file is empty" >&2; exit 1; }

  run_capture "$target" pack docs/sample-cli.warc.gz -o "$TMPDIR/$target-gz.wacz" --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: pack warc.gz exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["format"] == "warc.gz" and d["records"] == 4 and d["warc_entry"] == "archive/sample-cli.warc.gz"'
  [ -s "$TMPDIR/$target-gz.wacz" ] || { echo "ERROR: pack output missing" >&2; exit 1; }

  run_capture "$target" verify "$TMPDIR/$target-gz.wacz" --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: verify packed wacz exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is True and d["wacz_version"] == "1.1.1" and d["range_verified_records"] == 2'

  run_capture "$target" pack docs/sample-cli.warc -o "$TMPDIR/$target-warc.wacz" --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: pack warc exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["format"] == "warc" and d["records"] == 4 and d["warc_entry"] == "archive/sample-cli.warc.gz"'

  run_capture "$target" verify "$TMPDIR/$target-warc.wacz" --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: verify packed warc wacz exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is True and d["range_verified_records"] == 2'

  run_capture "$target" clean docs/sample-cli.warc.gz -o "$TMPDIR/$target.jsonl" --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: clean exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["kept_documents"] == 1 and d["dropped"]["non_html"] == 2 and d["dropped"]["http_status"] == 1'
  "${PYTHON_BIN}" - "$TMPDIR/$target.jsonl" <<'PY'
import json, pathlib, sys
lines = [l for l in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines() if l.strip()]
assert len(lines) == 1, len(lines)
doc = json.loads(lines[0])
assert doc["url"] == "https://example.org/moonbit/warc.html"
assert doc["title"] == "MoonBit WARC CLI Sample"
assert "MoonBit WARC tools" in doc["text"]
PY

  "${PYTHON_BIN}" - "$TMPDIR/$target-gz.wacz" "$TMPDIR/$target-corrupt.wacz" <<'PY'
import pathlib, sys
data = pathlib.Path(sys.argv[1]).read_bytes()
pathlib.Path(sys.argv[2]).write_bytes(data[:100])
PY
  run_capture "$target" verify "$TMPDIR/$target-corrupt.wacz" --json
  [ "$CODE" -eq 1 ] || { echo "ERROR: corrupt verify exit $CODE (expected 1)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is False and "error" in d'

  run_capture "$target" validate "$TMPDIR/$target-corrupt.wacz" --json
  [ "$CODE" -eq 1 ] || { echo "ERROR: corrupt validate exit $CODE (expected 1)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is False and "error" in d'

  expect_code 2 "$target" inspect
  expect_code 2 "$target" inspect "$TMPDIR/missing.warc"
  expect_code 2 "$target" bogus
  expect_code 2 "$target" validate docs/sample-cli.warc --strict --compat
  expect_code 2 "$target" pack docs/sample-cli.warc
  expect_code 2 "$target" clean docs/sample-cli.warc
  expect_code 2 "$target" index docs/sample-cli.warc --format bogus
  expect_code 1 "$target" inspect "$TMPDIR/unknown.bin"

  echo "=== CLI smoke ($target) PASSED ==="
done

echo "=== ALL CLI SMOKE CHECKS PASSED ==="
