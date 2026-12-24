#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

if ! command -v moon >/dev/null 2>&1; then
  REAL_HOME="${HOME}"
  for cand in "${MOON_HOME:-}/bin" "${HOME}/.moon/bin" "${REAL_HOME}/.moon/bin"; do [ -x "${cand}/moon" ] && { export PATH="${cand}:$PATH"; break; }; done
fi
if ! command -v moon >/dev/null 2>&1; then
  echo "ERROR: moon not found in PATH" >&2
  exit 1
fi

PYTHON_BIN=""
for py_cand in "${PYTHON:-}" python3 python; do
  if [ -n "${py_cand}" ] && command -v "${py_cand}" >/dev/null 2>&1 && "${py_cand}" -c 'import sys; sys.exit(0 if sys.version_info[0] >= 3 else 1)' >/dev/null 2>&1; then PYTHON_BIN="${py_cand}"; break; fi
done
if [ -z "${PYTHON_BIN}" ]; then
  echo "ERROR: Python 3 interpreter not found (tried PYTHON, python3, python)" >&2
  exit 1
fi

TMPDIR="$(mktemp -d)"
export TMPDIR
RANGE_PID=""
trap 'if [ -n "$RANGE_PID" ]; then kill "$RANGE_PID" 2>/dev/null || true; fi; rm -rf "$TMPDIR"' EXIT

run_cli() { local target="$1"; shift; moon run cmd/moon-warc --target "$target" -- "$@"; }
json_check() { "${PYTHON_BIN}" -c 'import json, sys
d = json.load(sys.stdin)
assert eval(sys.argv[1]), sys.argv[1]' "$1"; }
run_capture() { local target="$1"; shift; set +e; OUT="$(run_cli "$target" "$@" 2>"$TMPDIR/stderr.txt")"; CODE=$?; set -e; ERR="$(cat "$TMPDIR/stderr.txt")"; }
check() {
  local expected="$1" expr="$2"; shift 2
  run_capture "$target" "$@"
  if [ "$CODE" -ne "$expected" ]; then
    echo "ERROR: expected exit $expected, got $CODE for: $*" >&2
    printf '%s\n%s\n' "$OUT" "$ERR" >&2
    exit 1
  fi
  [ -z "$expr" ] || printf '%s' "$OUT" | json_check "$expr"
}

"${PYTHON_BIN}" - <<'PY'
import base64, hashlib, os, pathlib, shutil
def b32_sha1(data: bytes) -> str:
    return "sha1:" + base64.b32encode(hashlib.sha1(data).digest()).decode("ascii")
def record(headers, payload: bytes) -> bytes:
    return ("\r\n".join(["WARC/1.1"] + [f"{k}: {v}" for k, v in headers]) + "\r\n\r\n").encode("utf-8") + payload + b"\r\n\r\n"
tmp = pathlib.Path(os.environ["TMPDIR"])
def w(name, data):
    (tmp / name).write_bytes(data)
raw_body = b"5\r\nhello\r\n0\r\n\r\n"
chunked_payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\n\r\n" + raw_body
w("raw-chunked.warc", record([("WARC-Type", "response"), ("WARC-Record-ID", "<urn:uuid:cli-smoke-chunked>"), ("WARC-Date", "2026-12-24T00:00:00Z"), ("WARC-Target-URI", "https://example.org/chunked"), ("Content-Type", "application/http; msgtype=response"), ("Content-Length", str(len(chunked_payload))), ("WARC-Block-Digest", b32_sha1(chunked_payload)), ("WARC-Payload-Digest", b32_sha1(raw_body))], chunked_payload))
bad_payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nContent-Length: 5\r\n\r\nhello"
bad = record([("WARC-Type", "response"), ("WARC-Record-ID", "<urn:uuid:cli-smoke-bad>"), ("WARC-Date", "2026-12-24T00:00:00Z"), ("WARC-Target-URI", "https://example.org/bad"), ("Content-Type", "application/http; msgtype=response"), ("Content-Length", str(len(bad_payload))), ("WARC-Block-Digest", b32_sha1(bad_payload)), ("WARC-Payload-Digest", b32_sha1(b"world"))], bad_payload)
w("bad-digest.warc", bad)
sample = pathlib.Path("docs/sample-cli.warc").read_bytes()
w("truncated.warc", sample[:-20])
sample_gz = pathlib.Path("docs/sample-cli.warc.gz").read_bytes()
w("truncated.warc.gz", sample_gz[:-20])
w("big.warc.gz", sample_gz * 100)
w("unknown.bin", b"not a warc archive\n")
batch = tmp / "batch"
(batch / "nested").mkdir(parents=True)
for src, dst in [("docs/sample-cli.warc", batch / "sample-cli.warc"), ("docs/sample-cli.warc.gz", batch / "sample-cli.warc.gz"), ("docs/sample-timemachine.wacz", batch / "sample-timemachine.wacz"), ("docs/sample-cli.warc", batch / "nested" / "copy.warc")]:
    shutil.copy(src, dst)
w("batch/bad.warc", bad)
(batch / "notes.txt").write_text("ignore me", encoding="utf-8")
w("corrupt-tail.warc", sample + b"WARC/1.1\r\nContent-Length: abc\r\n\r\n")
bad_version = b"WARC/9.9\r\nWARC-Type: resource\r\nWARC-Record-ID: <urn:uuid:cli-bad-version>\r\nWARC-Date: 2026-12-24T00:00:00Z\r\nWARC-Target-URI: https://example.org/bad-version\r\nContent-Length: 0\r\n\r\n\r\n"
w("bad-version.warc", sample + bad_version)
seg_raw_body = b"5\r\nhello\r\n0\r\n\r\n"
seg_full = b"HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nTransfer-Encoding: chunked\r\n\r\n" + seg_raw_body
seg_split = len(seg_full) // 2
seg1, seg2 = seg_full[:seg_split], seg_full[seg_split:]
seg_origin = record([("WARC-Type", "response"), ("WARC-Record-ID", "<urn:uuid:cli-seg-orig>"), ("WARC-Date", "2026-12-24T00:00:00Z"), ("WARC-Target-URI", "https://example.org/segmented"), ("Content-Type", "application/http; msgtype=response"), ("WARC-Segment-Number", "1"), ("WARC-Payload-Digest", b32_sha1(seg_raw_body)), ("WARC-Block-Digest", b32_sha1(seg1)), ("Content-Length", str(len(seg1)))], seg1)
seg_cont = record([("WARC-Type", "continuation"), ("WARC-Record-ID", "<urn:uuid:cli-seg-cont>"), ("WARC-Date", "2026-12-24T00:00:00Z"), ("WARC-Target-URI", "https://example.org/segmented"), ("WARC-Segment-Origin-ID", "<urn:uuid:cli-seg-orig>"), ("WARC-Segment-Number", "2"), ("WARC-Segment-Total-Length", str(len(seg_full))), ("WARC-Payload-Digest", b32_sha1(seg_raw_body)), ("WARC-Block-Digest", b32_sha1(seg2)), ("Content-Length", str(len(seg2)))], seg2)
w("seg-rawchunk.warc", seg_origin + seg_cont)
nonhttp_payload = b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\n\r\n" + seg_raw_body
nonhttp = record([("WARC-Type", "response"), ("WARC-Record-ID", "<urn:uuid:cli-nonhttp>"), ("WARC-Date", "2026-12-24T00:00:00Z"), ("WARC-Target-URI", "https://example.org/nonhttp"), ("Content-Type", "text/plain"), ("Content-Length", str(len(nonhttp_payload))), ("WARC-Block-Digest", b32_sha1(nonhttp_payload)), ("WARC-Payload-Digest", b32_sha1(seg_raw_body))], nonhttp_payload)
w("nonhttp.warc", nonhttp)
w("trailing-garbage.warc", sample + b"garbage after valid records\r\n")
w("plain-as.warc.gz", sample)
w("upper.WARC", sample)
w("many-invalid.warc", b"".join(record([("WARC-Type", "resource"), ("WARC-Date", "2026-12-24T00:00:00Z"), ("WARC-Target-URI", f"https://example.org/invalid/{i}"), ("Content-Length", "0")], b"") for i in range(1500)))
PY

RANGE_PORT="$("${PYTHON_BIN}" -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
"${PYTHON_BIN}" - "$RANGE_PORT" "$ROOT/docs" >"$TMPDIR/range-server.log" 2>&1 <<'PY' &
import http.server, os, re, sys, socketserver
port, root = int(sys.argv[1]), sys.argv[2]
class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def do_GET(self):
        path = self.path.split("?")[0]
        no_range = path.startswith("/norange/")
        if no_range:
            path = path[len("/norange"):]
        fp = os.path.join(root, path.lstrip("/"))
        if not os.path.isfile(fp):
            self.send_response(404); self.send_header("Content-Length", "0"); self.end_headers(); return
        data = open(fp, "rb").read()
        rng = self.headers.get("Range")
        if rng and not no_range:
            m = re.match(r"bytes=(\d+)-(\d+)", rng)
            s, e = int(m.group(1)), min(int(m.group(2)), len(data) - 1)
            chunk = data[s:e+1]
            self.send_response(206); self.send_header("Content-Range", f"bytes {s}-{e}/{len(data)}"); self.send_header("Content-Length", str(len(chunk))); self.end_headers(); self.wfile.write(chunk)
        else:
            self.send_response(200); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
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
        socket.create_connection(("127.0.0.1", port), timeout=0.5).close()
        sys.exit(0)
    except OSError:
        time.sleep(0.1)
sys.exit(1)
PY

for target in native js; do
  echo "=== CLI smoke ($target) ==="
  run_capture "$target" --version
  [ "$CODE" -eq 0 ] || { echo "ERROR: --version exit $CODE" >&2; exit 1; }
  grep -q '^moon-warc ' <<< "$OUT" || { echo "ERROR: unexpected --version output: $OUT" >&2; exit 1; }
  run_capture "$target" --help
  [ "$CODE" -eq 0 ] || { echo "ERROR: --help exit $CODE" >&2; exit 1; }
  for cmd in inspect validate index pack verify clean replay; do grep -q "$cmd" <<< "$OUT" || { echo "ERROR: --help missing command $cmd" >&2; exit 1; }; done
  check 0 'd["format"] == "warc" and d["records"] == 4 and d["types"]["response"] == 2 and d["offsets"]["first"] == 0 and d["offsets"]["last"] == 1811' inspect docs/sample-cli.warc --json
  check 0 'd["format"] == "warc.gz" and d["records"] == 4 and d["offsets"]["first"] == 0 and d["offsets"]["last"] == 1199 and d["offsets"]["total_record_bytes"] == 1615' inspect docs/sample-cli.warc.gz --json
  check 0 'd["format"] == "wacz" and d["records"] == 5 and d["wacz"]["wacz_version"] == "1.1.1" and d["wacz"]["range_verified_records"] == 4' inspect docs/sample-timemachine.wacz --json
  check 0 'd["format"] == "warc.gz" and d["records"] == 400 and d["types"]["response"] == 200 and d["size_bytes"] == 161500 and d["offsets"]["last"] == 161084' inspect "$TMPDIR/big.warc.gz" --json
  check 0 'd["valid"] is True and d["error_count"] == 0 and d["mode"] == "strict"' validate docs/sample-cli.warc --json
  check 0 'd["valid"] is True and d["record_count"] == 4' validate docs/sample-cli.warc.gz --json
  check 0 'd["valid"] is True and d["wacz_verified"] is True and d["wacz_version"] == "1.1.1"' validate docs/sample-timemachine.wacz --json
  check 1 'd["valid"] is False and d["error_count"] >= 1 and d["diagnostics"][0]["code"] == "PAYLOAD_DIGEST_MISMATCH"' validate "$TMPDIR/bad-digest.warc" --json
  check 1 'd["valid"] is False and d["mode"] == "strict"' validate "$TMPDIR/raw-chunked.warc" --strict --json
  check 0 'd["valid"] is True and d["mode"] == "compat" and d["warning_count"] == 1 and d["diagnostics"][0]["code"] == "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"' validate "$TMPDIR/raw-chunked.warc" --compat --json
  check 1 '' validate "$TMPDIR/truncated.warc" --strict --json
  check 0 'd["valid"] is True and d["record_count"] == 3 and d["diagnostics"][0]["code"] == "TRUNCATED_ARCHIVE"' validate "$TMPDIR/truncated.warc" --compat --json
  check 1 '' validate "$TMPDIR/truncated.warc.gz" --strict --json
  check 0 'd["valid"] is True and d["record_count"] == 3 and d["diagnostics"][0]["code"] == "TRUNCATED_ARCHIVE"' validate "$TMPDIR/truncated.warc.gz" --compat --json
  check 1 'd["valid"] is False and "InvalidVersion" in d["error"]' validate "$TMPDIR/bad-version.warc" --compat --json
  check 1 'd["valid"] is False and d["error_count"] == 2' validate "$TMPDIR/seg-rawchunk.warc" --strict --json
  check 0 'd["valid"] is True and d["error_count"] == 0 and d["warning_count"] == 2 and all(x["code"] == "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED" and x["severity"] == "warning" for x in d["diagnostics"])' validate "$TMPDIR/seg-rawchunk.warc" --compat --json
  check 1 'd["valid"] is False and d["error_count"] == 1 and d["diagnostics"][0]["code"] == "PAYLOAD_DIGEST_MISMATCH"' validate "$TMPDIR/nonhttp.warc" --compat --json
  check 0 'd["valid"] is True and d["diagnostics"][0]["code"] == "TRUNCATED_ARCHIVE" and d["diagnostics"][0]["offset"] == 2419' validate "$TMPDIR/trailing-garbage.warc" --compat --json
  check 1 'd["valid"] is False and d["error_count"] == 1500' validate "$TMPDIR/many-invalid.warc" --json
  [ "${#OUT}" -gt 16384 ] || { echo "ERROR: large JSON output truncated (${#OUT} bytes)" >&2; exit 1; }
  check 2 '' index "$TMPDIR/unknown.bin" --format bogus
  printf '%s' "$ERR" | grep -q "unsupported index format 'bogus'" || { echo "ERROR: index bogus format missing usage message: $ERR" >&2; exit 1; }
  check 2 '' index docs/sample-cli.warc --format bogus
  check 1 'd["valid"] is False and d["mode"] == "compat" and "error" in d' validate "$TMPDIR/corrupt-tail.warc" --compat --json
  check 0 '' index docs/sample-cli.warc --format cdxj
  grep -q 'org,example)/moonbit/warc.html' <<< "$OUT" || { echo "ERROR: cdxj output missing SURT line" >&2; exit 1; }
  check 0 '' index docs/sample-cli.warc --format cdx11
  grep -q '^ CDX N b a m s k r M S V g$' <<< "$OUT" || { echo "ERROR: cdx11 output missing header" >&2; exit 1; }
  check 0 '' index docs/sample-cli.warc.gz --format cdxj -o "$TMPDIR/$target.cdxj"
  [ -s "$TMPDIR/$target.cdxj" ] || { echo "ERROR: index -o file is empty" >&2; exit 1; }
  check 0 'd["format"] == "warc.gz" and d["records"] == 4 and d["warc_entry"] == "archive/sample-cli.warc.gz"' pack docs/sample-cli.warc.gz -o "$TMPDIR/$target-gz.wacz" --json
  [ -s "$TMPDIR/$target-gz.wacz" ] || { echo "ERROR: pack output missing" >&2; exit 1; }
  check 0 'd["valid"] is True and d["wacz_version"] == "1.1.1" and d["range_verified_records"] == 2' verify "$TMPDIR/$target-gz.wacz" --json
  check 0 'd["format"] == "warc" and d["records"] == 4 and d["warc_entry"] == "archive/sample-cli.warc.gz"' pack docs/sample-cli.warc -o "$TMPDIR/$target-warc.wacz" --json
  check 0 'd["format"] == "warc" and d["warc_entry"] == "archive/plain-as.warc.gz"' pack "$TMPDIR/plain-as.warc.gz" -o "$TMPDIR/$target-plain-as.wacz" --json
  check 0 'd["format"] == "warc" and d["warc_entry"] == "archive/upper.WARC.gz"' pack "$TMPDIR/upper.WARC" -o "$TMPDIR/$target-upper.wacz" --json
  check 0 'd["valid"] is True and d["range_verified_records"] == 2' verify "$TMPDIR/$target-warc.wacz" --json
  check 0 'd["kept_documents"] == 1 and d["dropped"]["non_html"] == 2 and d["dropped"]["http_status"] == 1' clean docs/sample-cli.warc.gz -o "$TMPDIR/$target.jsonl" --json
  "${PYTHON_BIN}" - "$TMPDIR/$target.jsonl" <<'PY'
import json, pathlib, sys
lines = [l for l in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines() if l.strip()]
assert len(lines) == 1, len(lines)
doc = json.loads(lines[0])
assert doc["url"] == "https://example.org/moonbit/warc.html" and doc["title"] == "MoonBit WARC CLI Sample" and "MoonBit WARC tools" in doc["text"]
PY
  check 0 'd["summary"]["files"] == 5 and d["summary"]["ok"] == 5 and d["summary"]["failed"] == 0 and d["summary"]["records"] == 18' inspect "$TMPDIR/batch" --json
  check 0 'd["summary"]["files"] == 2 and d["summary"]["records"] == 5' inspect docs/sample-cli.warc "$TMPDIR/batch/bad.warc" --json
  check 2 'd["summary"]["files"] == 2 and d["summary"]["ok"] == 1 and d["summary"]["failed"] == 1 and "error" in d["files"][1]' inspect docs/sample-cli.warc "$TMPDIR/missing.warc" --json
  check 1 'd["summary"]["files"] == 5 and d["summary"]["valid"] == 4 and d["summary"]["invalid"] == 1 and d["summary"]["failed"] == 0 and d["summary"]["error_count"] == 1' validate "$TMPDIR/batch" --json
  check 0 'd["summary"]["files"] == 2 and d["summary"]["valid"] == 2 and d["summary"]["invalid"] == 0' validate docs/sample-cli.warc docs/sample-timemachine.wacz --json
  check 0 'd["file_count"] == 5 and d["records"] == 18 and d["kept_documents"] == 4 and d["dropped"]["exact_dup"] == 2' clean "$TMPDIR/batch" -o "$TMPDIR/$target-batch.jsonl" --json
  [ -s "$TMPDIR/$target-batch.jsonl" ] || { echo "ERROR: batch clean output missing" >&2; exit 1; }
  check 0 'd["url"] == "https://moonbit-archive.org/index.html" and d["timestamp"] == "20261204080000" and d["http_status"] == 200 and d["mime"] == "text/html" and d["body_bytes"] == 1103 and d["stats"]["request_count"] >= 4 and d["stats"]["bandwidth_saved_pct"] > 70 and d["requests"][0]["tag"] == "tail" and "MoonBit WARC Time Machine" in d["body_text"]' replay "http://127.0.0.1:$RANGE_PORT/sample-timemachine.wacz" --url https://moonbit-archive.org/index.html --timestamp 20261204080000 --tail-bytes 2048 --json
  check 0 'd["url"] == "https://moonbit-archive.org/index.html" and d["timestamp"] == "20261204080000"' replay "http://127.0.0.1:$RANGE_PORT/sample-timemachine.wacz" --tail-bytes 2048 --json
  check 0 'd["mime"] == "application/octet-stream" and d["body_bytes"] == 49152 and d["output"] is not None' replay "http://127.0.0.1:$RANGE_PORT/sample-timemachine.wacz" --url https://moonbit-archive.org/assets/dataset.bin --tail-bytes 2048 -o "$TMPDIR/$target-body.bin" --json
  [ "$(wc -c < "$TMPDIR/$target-body.bin")" -eq 49152 ] || { echo "ERROR: replay -o body size mismatch" >&2; exit 1; }
  check 1 '' replay "http://127.0.0.1:$RANGE_PORT/sample-timemachine.wacz" --url https://moonbit-archive.org/missing --tail-bytes 2048 --json
  check 2 '' replay "http://127.0.0.1:$RANGE_PORT/missing.wacz" --json
  check 2 '' replay "http://127.0.0.1:$RANGE_PORT/norange/sample-timemachine.wacz" --json
  check 2 '' replay "http://127.0.0.1:$RANGE_PORT/sample-timemachine.wacz" --tail-bytes 0
  check 2 '' replay
  "${PYTHON_BIN}" -c 'import pathlib, sys; d = pathlib.Path(sys.argv[1]).read_bytes(); pathlib.Path(sys.argv[2]).write_bytes(d[:100])' "$TMPDIR/$target-gz.wacz" "$TMPDIR/$target-corrupt.wacz"
  check 1 'd["valid"] is False and "error" in d' verify "$TMPDIR/$target-corrupt.wacz" --json
  check 1 'd["valid"] is False and "error" in d' validate "$TMPDIR/$target-corrupt.wacz" --json
  check 2 '' inspect
  check 2 '' inspect "$TMPDIR/missing.warc"
  check 2 '' bogus
  check 2 '' validate docs/sample-cli.warc --strict --compat
  check 2 '' pack docs/sample-cli.warc
  check 2 '' clean docs/sample-cli.warc
  check 2 '' index docs/sample-cli.warc --format bogus
  check 1 '' inspect "$TMPDIR/unknown.bin"
  echo "=== CLI smoke ($target) PASSED ==="
done

echo "=== ALL CLI SMOKE CHECKS PASSED ==="
