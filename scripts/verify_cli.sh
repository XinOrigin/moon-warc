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
RANGE_PID=""
trap 'if [ -n "$RANGE_PID" ]; then kill "$RANGE_PID" 2>/dev/null || true; fi; rm -rf "$TMPDIR"' EXIT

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

import shutil
batch = pathlib.Path(tmp, "batch")
(batch / "nested").mkdir(parents=True)
shutil.copy("docs/sample-cli.warc", batch / "sample-cli.warc")
shutil.copy("docs/sample-cli.warc.gz", batch / "sample-cli.warc.gz")
shutil.copy("docs/sample-timemachine.wacz", batch / "sample-timemachine.wacz")
shutil.copy("docs/sample-cli.warc", batch / "nested" / "copy.warc")
(batch / "bad.warc").write_bytes(bad)
(batch / "notes.txt").write_text("ignore me", encoding="utf-8")
pathlib.Path(tmp, "corrupt-tail.warc").write_bytes(
    sample + b"WARC/1.1\r\nContent-Length: abc\r\n\r\n"
)

# Regression fixtures for CLI compat classification, segmented raw-chunked
# digests, non-HTTP payloads, trailing garbage offsets, and large JSON output.
bad_version = (
    b"WARC/9.9\r\n"
    b"WARC-Type: resource\r\n"
    b"WARC-Record-ID: <urn:uuid:cli-bad-version>\r\n"
    b"WARC-Date: 2026-12-24T00:00:00Z\r\n"
    b"WARC-Target-URI: https://example.org/bad-version\r\n"
    b"Content-Length: 0\r\n\r\n\r\n"
)
pathlib.Path(tmp, "bad-version.warc").write_bytes(sample + bad_version)

seg_raw_body = b"5\r\nhello\r\n0\r\n\r\n"
seg_full = (
    b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\n"
    b"Transfer-Encoding: chunked\r\n\r\n" + seg_raw_body
)
seg_split = len(seg_full) // 2
seg1 = seg_full[:seg_split]
seg2 = seg_full[seg_split:]
seg_origin = record([
    ("WARC-Type", "response"),
    ("WARC-Record-ID", "<urn:uuid:cli-seg-orig>"),
    ("WARC-Date", "2026-12-24T00:00:00Z"),
    ("WARC-Target-URI", "https://example.org/segmented"),
    ("Content-Type", "application/http; msgtype=response"),
    ("WARC-Segment-Number", "1"),
    ("WARC-Payload-Digest", b32_sha1(seg_raw_body)),
    ("WARC-Block-Digest", b32_sha1(seg1)),
    ("Content-Length", str(len(seg1))),
], seg1)
seg_cont = record([
    ("WARC-Type", "continuation"),
    ("WARC-Record-ID", "<urn:uuid:cli-seg-cont>"),
    ("WARC-Date", "2026-12-24T00:00:00Z"),
    ("WARC-Target-URI", "https://example.org/segmented"),
    ("WARC-Segment-Origin-ID", "<urn:uuid:cli-seg-orig>"),
    ("WARC-Segment-Number", "2"),
    ("WARC-Segment-Total-Length", str(len(seg_full))),
    ("WARC-Payload-Digest", b32_sha1(seg_raw_body)),
    ("WARC-Block-Digest", b32_sha1(seg2)),
    ("Content-Length", str(len(seg2))),
], seg2)
pathlib.Path(tmp, "seg-rawchunk.warc").write_bytes(seg_origin + seg_cont)

nonhttp_payload = (
    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n"
    b"Transfer-Encoding: chunked\r\n\r\n" + seg_raw_body
)
nonhttp = record([
    ("WARC-Type", "response"),
    ("WARC-Record-ID", "<urn:uuid:cli-nonhttp>"),
    ("WARC-Date", "2026-12-24T00:00:00Z"),
    ("WARC-Target-URI", "https://example.org/nonhttp"),
    ("Content-Type", "text/plain"),
    ("Content-Length", str(len(nonhttp_payload))),
    ("WARC-Block-Digest", b32_sha1(nonhttp_payload)),
    ("WARC-Payload-Digest", b32_sha1(seg_raw_body)),
], nonhttp_payload)
pathlib.Path(tmp, "nonhttp.warc").write_bytes(nonhttp)

pathlib.Path(tmp, "trailing-garbage.warc").write_bytes(
    sample + b"garbage after valid records\r\n"
)
pathlib.Path(tmp, "plain-as.warc.gz").write_bytes(sample)
pathlib.Path(tmp, "upper.WARC").write_bytes(sample)

many_invalid = b"".join(
    record([
        ("WARC-Type", "resource"),
        ("WARC-Date", "2026-12-24T00:00:00Z"),
        ("WARC-Target-URI", f"https://example.org/invalid/{i}"),
        ("Content-Length", "0"),
    ], b"")
    for i in range(1500)
)
pathlib.Path(tmp, "many-invalid.warc").write_bytes(many_invalid)
PY

RANGE_PORT="$("${PYTHON_BIN}" -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
"${PYTHON_BIN}" - "$RANGE_PORT" "$ROOT/docs" >"$TMPDIR/range-server.log" 2>&1 <<'PY' &
import http.server, os, re, sys, socketserver
port = int(sys.argv[1])
root = sys.argv[2]
class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def do_GET(self):
        path = self.path.split("?")[0]
        no_range = path.startswith("/norange/")
        if no_range:
            path = path[len("/norange"):]
        fp = os.path.join(root, path.lstrip("/"))
        if not os.path.isfile(fp):
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        data = open(fp, "rb").read()
        rng = self.headers.get("Range")
        if rng and not no_range:
            m = re.match(r"bytes=(\d+)-(\d+)", rng)
            s, e = int(m.group(1)), int(m.group(2))
            e = min(e, len(data) - 1)
            chunk = data[s:e+1]
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {s}-{e}/{len(data)}")
            self.send_header("Content-Length", str(len(chunk)))
            self.end_headers()
            self.wfile.write(chunk)
        else:
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
    def log_message(self, *args):
        pass
class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
Server(("127.0.0.1", port), Handler).serve_forever()
PY
RANGE_PID=$!
"${PYTHON_BIN}" - "$RANGE_PORT" <<'PY'
import socket, sys, time
port = int(sys.argv[1])
deadline = time.time() + 10
while time.time() < deadline:
    try:
        s = socket.create_connection(("127.0.0.1", port), timeout=0.5)
        s.close()
        sys.exit(0)
    except OSError:
        time.sleep(0.1)
sys.exit(1)
PY

for target in native js; do
  echo "=== CLI smoke ($target) ==="

  run_capture "$target" --version
  [ "$CODE" -eq 0 ] || { echo "ERROR: --version exit $CODE" >&2; exit 1; }
  grep -q '^moon-warc ' <<< "$OUT" || {
    echo "ERROR: unexpected --version output: $OUT" >&2
    exit 1
  }

  run_capture "$target" --help
  [ "$CODE" -eq 0 ] || { echo "ERROR: --help exit $CODE" >&2; exit 1; }
  for cmd in inspect validate index pack verify clean replay; do
    grep -q "$cmd" <<< "$OUT" || {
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

  run_capture "$target" validate "$TMPDIR/bad-version.warc" --compat --json
  [ "$CODE" -eq 1 ] || { echo "ERROR: compat bad version exit $CODE (expected 1)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is False and "InvalidVersion" in d["error"]'

  run_capture "$target" validate "$TMPDIR/seg-rawchunk.warc" --strict --json
  [ "$CODE" -eq 1 ] || { echo "ERROR: strict segmented raw-chunked exit $CODE (expected 1)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is False and d["error_count"] == 2'

  run_capture "$target" validate "$TMPDIR/seg-rawchunk.warc" --compat --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: compat segmented raw-chunked exit $CODE (expected 0)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is True and d["error_count"] == 0 and d["warning_count"] == 2 and all(x["code"] == "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED" and x["severity"] == "warning" for x in d["diagnostics"])'

  run_capture "$target" validate "$TMPDIR/nonhttp.warc" --compat --json
  [ "$CODE" -eq 1 ] || { echo "ERROR: compat non-HTTP payload exit $CODE (expected 1)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is False and d["error_count"] == 1 and d["diagnostics"][0]["code"] == "PAYLOAD_DIGEST_MISMATCH"'

  run_capture "$target" validate "$TMPDIR/trailing-garbage.warc" --compat --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: compat trailing garbage exit $CODE (expected 0)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is True and d["diagnostics"][0]["code"] == "TRUNCATED_ARCHIVE" and d["diagnostics"][0]["offset"] == 2419'

  run_capture "$target" validate "$TMPDIR/many-invalid.warc" --json
  [ "$CODE" -eq 1 ] || { echo "ERROR: many invalid validate exit $CODE (expected 1)" >&2; exit 1; }
  [ "${#OUT}" -gt 16384 ] || { echo "ERROR: large JSON output truncated (${#OUT} bytes)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is False and d["error_count"] == 1500'

  run_capture "$target" index "$TMPDIR/unknown.bin" --format bogus
  [ "$CODE" -eq 2 ] || { echo "ERROR: index bogus format on unknown input exit $CODE (expected 2)" >&2; exit 1; }
  printf '%s' "$ERR" | grep -q "unsupported index format 'bogus'" || {
    echo "ERROR: index bogus format missing usage message: $ERR" >&2
    exit 1
  }

  run_capture "$target" index docs/sample-cli.warc --format bogus
  [ "$CODE" -eq 2 ] || { echo "ERROR: index bogus format exit $CODE (expected 2)" >&2; exit 1; }

  run_capture "$target" validate "$TMPDIR/corrupt-tail.warc" --compat --json
  [ "$CODE" -eq 1 ] || { echo "ERROR: compat structural corruption exit $CODE (expected 1)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["valid"] is False and d["mode"] == "compat" and "error" in d'

  run_capture "$target" index docs/sample-cli.warc --format cdxj
  [ "$CODE" -eq 0 ] || { echo "ERROR: index cdxj exit $CODE" >&2; exit 1; }
  grep -q 'org,example)/moonbit/warc.html' <<< "$OUT" || {
    echo "ERROR: cdxj output missing SURT line" >&2
    exit 1
  }

  run_capture "$target" index docs/sample-cli.warc --format cdx11
  [ "$CODE" -eq 0 ] || { echo "ERROR: index cdx11 exit $CODE" >&2; exit 1; }
  grep -q '^ CDX N b a m s k r M S V g$' <<< "$OUT" || {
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

  run_capture "$target" pack "$TMPDIR/plain-as.warc.gz" -o "$TMPDIR/$target-plain-as.wacz" --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: pack plain-as-warc.gz exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["format"] == "warc" and d["warc_entry"] == "archive/plain-as.warc.gz"'

  run_capture "$target" pack "$TMPDIR/upper.WARC" -o "$TMPDIR/$target-upper.wacz" --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: pack upper.WARC exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["format"] == "warc" and d["warc_entry"] == "archive/upper.WARC.gz"'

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

  run_capture "$target" inspect "$TMPDIR/batch" --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: batch inspect exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["summary"]["files"] == 5 and d["summary"]["ok"] == 5 and d["summary"]["failed"] == 0 and d["summary"]["records"] == 18'

  run_capture "$target" inspect docs/sample-cli.warc "$TMPDIR/batch/bad.warc" --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: multi-file inspect exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["summary"]["files"] == 2 and d["summary"]["records"] == 5'

  run_capture "$target" inspect docs/sample-cli.warc "$TMPDIR/missing.warc" --json
  [ "$CODE" -eq 2 ] || { echo "ERROR: batch inspect missing exit $CODE (expected 2)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["summary"]["files"] == 2 and d["summary"]["ok"] == 1 and d["summary"]["failed"] == 1 and "error" in d["files"][1]'

  run_capture "$target" validate "$TMPDIR/batch" --json
  [ "$CODE" -eq 1 ] || { echo "ERROR: batch validate exit $CODE (expected 1)" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["summary"]["files"] == 5 and d["summary"]["valid"] == 4 and d["summary"]["invalid"] == 1 and d["summary"]["failed"] == 0 and d["summary"]["error_count"] == 1'

  run_capture "$target" validate docs/sample-cli.warc docs/sample-timemachine.wacz --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: multi-file validate exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["summary"]["files"] == 2 and d["summary"]["valid"] == 2 and d["summary"]["invalid"] == 0'

  run_capture "$target" clean "$TMPDIR/batch" -o "$TMPDIR/$target-batch.jsonl" --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: batch clean exit $CODE" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["file_count"] == 5 and d["records"] == 18 and d["kept_documents"] == 4 and d["dropped"]["exact_dup"] == 2'
  [ -s "$TMPDIR/$target-batch.jsonl" ] || { echo "ERROR: batch clean output missing" >&2; exit 1; }

  run_capture "$target" replay "http://127.0.0.1:$RANGE_PORT/sample-timemachine.wacz" --url https://moonbit-archive.org/index.html --timestamp 20261204080000 --tail-bytes 2048 --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: replay exit $CODE" >&2; echo "$ERR" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["url"] == "https://moonbit-archive.org/index.html" and d["timestamp"] == "20261204080000" and d["http_status"] == 200 and d["mime"] == "text/html" and d["body_bytes"] == 1103 and d["stats"]["request_count"] >= 4 and d["stats"]["bandwidth_saved_pct"] > 70 and d["requests"][0]["tag"] == "tail" and "MoonBit WARC Time Machine" in d["body_text"]'

  run_capture "$target" replay "http://127.0.0.1:$RANGE_PORT/sample-timemachine.wacz" --tail-bytes 2048 --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: replay default target exit $CODE" >&2; echo "$ERR" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["url"] == "https://moonbit-archive.org/index.html" and d["timestamp"] == "20261204080000"'

  run_capture "$target" replay "http://127.0.0.1:$RANGE_PORT/sample-timemachine.wacz" --url https://moonbit-archive.org/assets/dataset.bin --tail-bytes 2048 -o "$TMPDIR/$target-body.bin" --json
  [ "$CODE" -eq 0 ] || { echo "ERROR: replay -o exit $CODE" >&2; echo "$ERR" >&2; exit 1; }
  printf '%s' "$OUT" | json_check 'd["mime"] == "application/octet-stream" and d["body_bytes"] == 49152 and d["output"] is not None'
  [ "$(wc -c < "$TMPDIR/$target-body.bin")" -eq 49152 ] || { echo "ERROR: replay -o body size mismatch" >&2; exit 1; }

  run_capture "$target" replay "http://127.0.0.1:$RANGE_PORT/sample-timemachine.wacz" --url https://moonbit-archive.org/missing --tail-bytes 2048 --json
  [ "$CODE" -eq 1 ] || { echo "ERROR: replay unknown URL exit $CODE (expected 1)" >&2; exit 1; }

  run_capture "$target" replay "http://127.0.0.1:$RANGE_PORT/missing.wacz" --json
  [ "$CODE" -eq 2 ] || { echo "ERROR: replay 404 exit $CODE (expected 2)" >&2; exit 1; }

  run_capture "$target" replay "http://127.0.0.1:$RANGE_PORT/norange/sample-timemachine.wacz" --json
  [ "$CODE" -eq 2 ] || { echo "ERROR: replay non-range exit $CODE (expected 2)" >&2; exit 1; }

  expect_code 2 "$target" replay "http://127.0.0.1:$RANGE_PORT/sample-timemachine.wacz" --tail-bytes 0
  expect_code 2 "$target" replay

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
