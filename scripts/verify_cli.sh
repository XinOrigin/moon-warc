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
import base64, gzip, hashlib, json, os, pathlib, shutil, zipfile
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
def resp_payload(body: bytes, ctype: str = "text/html", extra=(), status: str = "200 OK") -> bytes:
    head = [("Content-Type", ctype), ("Content-Length", str(len(body)))] + list(extra)
    return ("HTTP/1.1 " + status + "\r\n" + "\r\n".join(f"{k}: {v}" for k, v in head) + "\r\n\r\n").encode("utf-8") + body
single_records = []
for i in range(3):
    sbody = f"<html>single {i}</html>".encode("utf-8")
    spayload = resp_payload(sbody)
    single_records.append(record([("WARC-Type", "response"), ("WARC-Record-ID", f"<urn:uuid:cli-single-{i}>"), ("WARC-Date", f"2026-12-24T00:00:0{i + 1}Z"), ("WARC-Target-URI", f"https://example.org/single/{i}"), ("Content-Type", "application/http; msgtype=response"), ("Content-Length", str(len(spayload)))], spayload))
w("single-member.warc.gz", gzip.compress(b"".join(single_records)))
w("multi-member.warc.gz", b"".join(gzip.compress(r) for r in single_records))
multi_a = gzip.compress(b"".join(single_records[:2]))
multi_b = gzip.compress(single_records[2])
multi_cdx_lines = []
for member_name, member_bytes, recs, base in [("multi-a.warc.gz", multi_a, single_records[:2], 0), ("multi-b.warc.gz", multi_b, single_records[2:], 2)]:
    for j in range(len(recs)):
        i = base + j
        multi_cdx_lines.append(f"org,example)/single/{i} 2026122400000{i + 1} " + json.dumps({"url": f"https://example.org/single/{i}", "filename": member_name, "offset": "0", "length": str(len(member_bytes)), "warc-type": "response", "status": "200", "mime": "text/html"}, separators=(",", ":")))
multi_cdx = ("\n".join(multi_cdx_lines) + "\n").encode("utf-8")
multi_pages = (json.dumps({"format": "json-pages-1.0", "id": "pages", "title": "All Pages"}) + "\n" + json.dumps({"url": "https://example.org/single/0", "ts": "2026-12-24T00:00:01Z", "title": "Multi A"}) + "\n").encode("utf-8")
multi_resources = []
for path, raw in [("archive/multi-a.warc.gz", multi_a), ("archive/multi-b.warc.gz", multi_b), ("indexes/index.cdx", multi_cdx), ("pages/pages.jsonl", multi_pages)]:
    multi_resources.append({"name": os.path.basename(path), "path": path, "hash": "sha256:" + hashlib.sha256(raw).hexdigest(), "bytes": len(raw)})
multi_dp = json.dumps({"profile": "data-package", "wacz_version": "1.1.1", "title": "Multi Member WACZ", "mainPageUrl": "https://example.org/single/0", "mainPageDate": "2026-12-24T00:00:01Z", "resources": multi_resources}, separators=(",", ":")).encode("utf-8")
multi_dd = json.dumps({"path": "datapackage.json", "hash": "sha256:" + hashlib.sha256(multi_dp).hexdigest()}, separators=(",", ":")).encode("utf-8")
with zipfile.ZipFile(tmp / "multi-member.wacz", "w", zipfile.ZIP_STORED) as z:
    z.writestr("archive/multi-a.warc.gz", multi_a)
    z.writestr("archive/multi-b.warc.gz", multi_b)
    z.writestr("indexes/index.cdx", multi_cdx)
    z.writestr("pages/pages.jsonl", multi_pages)
    z.writestr("datapackage.json", multi_dp)
    z.writestr("datapackage-digest.json", multi_dd)
revisit_body = b"revisit body"
revisit_payload = resp_payload(revisit_body)
revisit_target = record([("WARC-Type", "response"), ("WARC-Record-ID", "<urn:uuid:cli-revisit-target>"), ("WARC-Date", "2026-12-24T00:00:01Z"), ("WARC-Target-URI", "https://example.org/revisit"), ("Content-Type", "application/http; msgtype=response"), ("Content-Length", str(len(revisit_payload))), ("WARC-Payload-Digest", b32_sha1(revisit_body))], revisit_payload)
revisit_rec = record([("WARC-Type", "revisit"), ("WARC-Record-ID", "<urn:uuid:cli-revisit>"), ("WARC-Date", "2026-12-24T00:00:02Z"), ("WARC-Target-URI", "https://example.org/revisit"), ("WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest"), ("WARC-Payload-Digest", b32_sha1(revisit_body)), ("WARC-Refers-To", "<urn:uuid:cli-revisit-target>"), ("Content-Type", "application/http; msgtype=response"), ("Content-Length", "0")], b"")
w("revisit.warc", revisit_target + revisit_rec)
unresolved_revisit = record([("WARC-Type", "revisit"), ("WARC-Record-ID", "<urn:uuid:cli-revisit-bad>"), ("WARC-Date", "2026-12-24T00:00:02Z"), ("WARC-Target-URI", "https://example.org/revisit"), ("WARC-Profile", "http://netpreserve.org/warc/1.1/revisit/identical-payload-digest"), ("WARC-Payload-Digest", b32_sha1(revisit_body)), ("WARC-Refers-To", "<urn:uuid:missing>"), ("Content-Type", "application/http; msgtype=response"), ("Content-Length", "0")], b"")
w("revisit-unresolved.warc", unresolved_revisit)
long_payload = resp_payload(b"long header body", extra=[("X-Long", "v" * 2000)])
w("long-header.warc", record([("WARC-Type", "response"), ("WARC-Record-ID", "<urn:uuid:cli-longhdr>"), ("WARC-Date", "2026-12-24T00:00:00Z"), ("WARC-Target-URI", "https://example.org/longhdr"), ("Content-Type", "application/http; msgtype=response"), ("Content-Length", str(len(long_payload)))], long_payload))
base_text = ("MoonBit is a modern programming language for cloud and edge computing. "
    "It compiles directly to WebAssembly, native binaries, and JavaScript. "
    "Web archives store HTTP responses with cryptographic digests and metadata. "
    "Corpus cleaning removes scripts, styles, navigation, and boilerplate. "
    "Deduplication uses exact SHA-256, SimHash locality-sensitive hashing, and MinHash LSH. ")
near_text = base_text.replace("modern", "contemporary")
other_text = ("Archival engineering preserves historical web pages for research and auditing. "
    "WARC files contain request and response records with headers and payloads. "
    "WACZ packages archives with indexes and manifests for replay. "
    "Quality metrics include length, language, duplicate lines, and token diversity. "
    "Datasets should record provenance so downstream users can verify sources. ")
def corpus_doc(rid, url, text, sha, char_count, quality, offset, length):
    return {"record_id": rid, "url": url, "surt": "", "date": "2026-12-24T00:00:00Z",
        "title": rid, "language": "en", "text": text, "char_count": char_count,
        "word_count": len(text.split()), "alpha_ratio": 0.8, "duplicate_line_ratio": 0.0,
        "unique_token_ratio": 0.9, "quality_score": quality, "content_sha256": sha,
        "simhash": "", "warc_offset": offset, "warc_length": length}
corpus_docs = [
    corpus_doc("doc1", "https://example.org/a", base_text, hashlib.sha256(base_text.encode()).hexdigest(), len(base_text), 0.8, 100, 500),
    corpus_doc("doc2", "https://mirror.example.org/a", base_text, hashlib.sha256(base_text.encode()).hexdigest(), len(base_text), 0.9, 600, 500),
    corpus_doc("doc3", "https://example.org/a2", near_text, hashlib.sha256(near_text.encode()).hexdigest(), len(near_text), 0.8, 1100, 520),
    corpus_doc("doc4", "https://other.example.net/b", other_text, hashlib.sha256(other_text.encode()).hexdigest(), len(other_text), 0.6, 1700, 480),
]
(tmp / "dedup-corpus.jsonl").write_text("\n".join(json.dumps(d) for d in corpus_docs) + "\n", encoding="utf-8")
(tmp / "bad-corpus.jsonl").write_text("not json\n", encoding="utf-8")
big_text = "a" * 600000
big_docs = [
    {"record_id": "big1", "url": "https://example.org/1", "text": big_text, "char_count": len(big_text), "word_count": 1, "content_sha256": hashlib.sha256(big_text.encode()).hexdigest()},
    {"record_id": "big2", "url": "https://example.org/2", "text": big_text, "char_count": len(big_text), "word_count": 1, "content_sha256": hashlib.sha256(big_text.encode()).hexdigest()},
]
(tmp / "big-corpus.jsonl").write_text("\n".join(json.dumps(d) for d in big_docs) + "\n", encoding="utf-8")
noids = [
    {"url": "https://example.org/n1", "text": base_text, "char_count": len(base_text), "word_count": 10, "quality_score": 0.8, "content_sha256": hashlib.sha256(base_text.encode()).hexdigest()},
    {"url": "https://example.org/n2", "text": base_text, "char_count": len(base_text), "word_count": 10, "quality_score": 0.8, "content_sha256": hashlib.sha256(base_text.encode()).hexdigest()},
    {"url": "https://example.org/n3", "text": other_text, "char_count": len(other_text), "word_count": 10, "quality_score": 0.6, "content_sha256": hashlib.sha256(other_text.encode()).hexdigest()},
]
(tmp / "noids.jsonl").write_text("\n".join(json.dumps(d) for d in noids) + "\n", encoding="utf-8")
big_dedup = [{"record_id": f"d{i}", "url": f"https://example.org/语料/{i}", "text": base_text, "char_count": len(base_text), "word_count": 10, "quality_score": 0.8, "content_sha256": hashlib.sha256(base_text.encode()).hexdigest()} for i in range(2000)]
(tmp / "big-dedup-corpus.jsonl").write_text("\n".join(json.dumps(d) for d in big_dedup) + "\n", encoding="utf-8")
zh_text = ("MoonBit 是一门面向云计算与边缘计算的现代编程语言，支持直接编译为高效紧凑的 WebAssembly、原生二进制与 JavaScript 目标代码，非常适合构建跨平台的网页归档与数据处理工具链。"
    "遵循 ISO 28500 标准的 WARC 1.1 网页归档格式完整保留了 HTTP 响应头、内容编码与加密校验摘要，配合多成员 Gzip 压缩布局与 CDXJ 索引即可实现低内存流式解析与精确字节范围定位。"
    "面向大语言模型训练的语料清洗流程需要去除脚本、样式表与导航栏噪声，自动识别文本语种并结合字符质量指标、SHA-256 精确去重以及 SimHash 与 MinHash 近似去重算法，持续沉淀高价值中文与多语种知识文档。")
gz_text = ("Gzip encoded archival documents preserve compressed HTTP responses with deterministic decompression. "
    "Streaming decoders validate checksums and member boundaries before corpus extraction begins. "
    "Researchers rely on reproducible decoding across native binaries and WebAssembly runtimes. "
    "Every capture records provenance so downstream datasets remain auditable and trustworthy. ")
xhtml_text = ("XHTML documents follow XML serialization rules while sharing HTML text extraction semantics. "
    "Archival pipelines normalize markup structure and remove navigation boilerplate before indexing. "
    "Deterministic extraction keeps quality metrics comparable across document formats and languages. "
    "Explicit content type filters ensure only intended captures enter the training corpus. ")
short_text = "Too short to keep."
low_text = "$$$ 99999 *** 88888 === !!! ### 123456 --- @@@ %%% 77777 *** $$$ 44444 === !!! ### 20260101 --- @@@ %%% 99% +++ *** === $$$ ### 55555 !!! @@@ 00000"
def html_plain(text: str) -> bytes:
    return f"<!DOCTYPE html><html><body><main><article><p>{text}</p></article></main></body></html>".encode("utf-8")
def warc_response(rid, url, date, body, status="200 OK", ctype="text/html; charset=utf-8", extra=()):
    payload = resp_payload(body, ctype=ctype, extra=extra, status=status)
    return record([("WARC-Type", "response"), ("WARC-Record-ID", f"<urn:uuid:{rid}>"), ("WARC-Date", date), ("WARC-Target-URI", url), ("Content-Type", "application/http; msgtype=response"), ("Content-Length", str(len(payload)))], payload)
w("bad-date.warc", warc_response("bad-date", "https://example.org/bad-date", "2026-02-30T00:00:00Z", b"undated capture"))
w("extract-status.warc", b"".join(
    warc_response(f"status-{code}", f"https://example.org/{code}", "2026-01-01T00:00:00Z",
                  html_plain(base_text), status=f"{code} Error", ctype="application/xhtml+xml")
    for code in (403, 404, 405, 406)
) + warc_response("html", "https://example.org/html", "2026-01-01T00:00:00Z", html_plain(base_text), status="404 Not Found"))
extract_records = [
    record([("WARC-Type", "warcinfo"), ("WARC-Record-ID", "<urn:uuid:info>"), ("WARC-Date", "2026-01-01T00:00:00Z"), ("Content-Length", "0")], b""),
    record([("WARC-Type", "request"), ("WARC-Record-ID", "<urn:uuid:req>"), ("WARC-Date", "2026-01-01T00:00:01Z"), ("WARC-Target-URI", "https://example.org/a"), ("Content-Type", "application/http; msgtype=request"), ("Content-Length", "0")], b""),
    warc_response("d1", "https://example.org/a", "2026-01-01T00:00:01Z", html_plain(base_text)),
    warc_response("d2", "https://mirror.example.org/a", "2026-01-01T00:00:02Z", html_plain(base_text)),
    warc_response("d3", "https://example.org/a2", "2026-01-02T00:00:03Z", html_plain(near_text)),
    warc_response("d4", "https://other.example.net/b", "2026-01-03T00:00:04Z", html_plain(other_text)),
    warc_response("zh1", "https://cn.example.org/zh", "2026-01-04T00:00:05Z", html_plain(zh_text)),
    warc_response("s1", "https://example.org/short", "2026-01-05T00:00:06Z", html_plain(short_text)),
    warc_response("lq1", "https://example.org/low", "2026-01-06T00:00:07Z", html_plain(low_text)),
    warc_response("nf1", "https://example.org/missing", "2026-01-07T00:00:08Z", html_plain(other_text), status="404 Not Found"),
    warc_response("tp1", "https://example.org/plain", "2026-01-08T00:00:09Z", other_text.encode("utf-8"), ctype="text/plain"),
    warc_response("gz1", "https://example.org/gz", "2026-01-09T00:00:10Z", gzip.compress(html_plain(gz_text)), extra=[("Content-Encoding", "gzip")]),
    warc_response("br1", "https://example.org/br", "2026-01-10T00:00:11Z", b"\x0b\x02\x80hello", extra=[("Content-Encoding", "br")]),
    warc_response("xhtml1", "https://example.org/xhtml", "2026-01-11T00:00:12Z", html_plain(xhtml_text), ctype="application/xhtml+xml"),
]
w("extract-fixture.warc", b"".join(extract_records))
long_words = [f"token{i:04d}" for i in range(250)]
long_text = " ".join(long_words) + ". " + " ".join("cap" + w for w in long_words) + "."
w("extract-long.warc", b"".join([
    warc_response("long1", "https://example.org/long", "2026-02-01T00:00:01Z", html_plain(long_text)),
    warc_response("short1", "https://example.org/short", "2026-02-01T00:00:02Z", html_plain(short_text)),
]))
w("extract-frac.warc", warc_response("frac1", "https://example.org/frac", "2026-01-01T00:00:00.500Z", html_plain(base_text)))
w("extract-empty.warc", b"")
w("extract-corrupt.warc", b"WARC/1.1\r\nContent-Length: abc\r\n\r\n")
alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
def crockford(b):
    v = int.from_bytes(b, "big") << 2
    return "".join(alphabet[(v >> (130 - 5 * (i + 1))) & 31] for i in range(26))
(tmp / "snap-id.txt").write_text("snap_" + crockford(hashlib.sha256(b"arc_SMOKE\x00765\x001046").digest()[:16]), encoding="utf-8")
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
  for cmd in inspect validate index pack verify clean replay snapshot extract dedup quality export; do grep -q "$cmd" <<< "$OUT" || { echo "ERROR: --help missing command $cmd" >&2; exit 1; }; done
  for cmd in index snapshot extract dedup quality export; do
    run_capture "$target" "$cmd" --help
    [ "$CODE" -eq 0 ] || { echo "ERROR: $cmd --help exit $CODE" >&2; exit 1; }
    grep -q "Usage: moon-warc $cmd" <<< "$OUT" || { echo "ERROR: $cmd --help missing usage" >&2; exit 1; }
  done
  run_capture "$target" extract --help
  [ "$CODE" -eq 0 ] || { echo "ERROR: extract --help exit $CODE" >&2; exit 1; }
  grep -q -- "--mime <m>" <<< "$OUT" || { echo "ERROR: extract --help missing --mime" >&2; exit 1; }
  grep -q -- "--status-min <n>" <<< "$OUT" || { echo "ERROR: extract --help missing --status-min" >&2; exit 1; }
  grep -q -- "--status-max <n>" <<< "$OUT" || { echo "ERROR: extract --help missing --status-max" >&2; exit 1; }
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
  SNAP_ID="$(cat "$TMPDIR/snap-id.txt")"
  check 0 '' index docs/sample-cli.warc --format jsonl --archive-id arc_SMOKE -o "$TMPDIR/$target-index.jsonl"
  "${PYTHON_BIN}" - "$TMPDIR/$target-index.jsonl" "$SNAP_ID" <<'PY'
import json, pathlib, sys
lines = [json.loads(l) for l in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines() if l.strip()]
assert len(lines) == 4, len(lines)
need = {"snapshot_id", "record_id", "offset", "length", "url", "surt", "timestamp", "mime", "status", "digest", "record_type", "filename"}
assert all(need <= set(x) for x in lines)
by_off = {x["offset"]: x for x in lines}
assert sorted(by_off) == [0, 329, 765, 1811], sorted(by_off)
assert by_off[765]["length"] == 1046 and by_off[765]["url"] == "https://example.org/moonbit/warc.html"
assert by_off[765]["snapshot_id"] == sys.argv[2]
assert all(x["filename"] == "sample-cli.warc" for x in lines)
PY
  check 2 '' index docs/sample-cli.warc --format jsonl
  printf '%s' "$ERR" | grep -q "archive-id" || { echo "ERROR: index jsonl missing archive-id message: $ERR" >&2; exit 1; }
  check 2 '' index docs/sample-cli.warc --format jsonl --archive-id ""
  check 0 '' index "$TMPDIR/single-member.warc.gz" --format jsonl --archive-id arc_SMOKE -o "$TMPDIR/$target-single.jsonl"
  check 0 '' index "$TMPDIR/multi-member.warc.gz" --format jsonl --archive-id arc_SMOKE -o "$TMPDIR/$target-multi.jsonl"
  check 0 '' index "$TMPDIR/multi-member.warc.gz" --format jsonl --archive-id other-archive
  printf '%s\n' "$OUT" > "$TMPDIR/$target-other.jsonl"
  "${PYTHON_BIN}" - "$TMPDIR/$target-single.jsonl" "$TMPDIR/$target-single-pick.json" <<'PY'
import json, pathlib, sys
lines = [json.loads(l) for l in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines() if l.strip()]
assert len(lines) == 3, len(lines)
assert len({x["offset"] for x in lines}) == 3
assert len({x["snapshot_id"] for x in lines}) == 3
assert lines[0]["offset"] == 0 and lines[1]["offset"] > 0 and lines[2]["offset"] > lines[1]["offset"]
assert lines[1]["url"] == "https://example.org/single/1"
pathlib.Path(sys.argv[2]).write_text(json.dumps(lines[1]), encoding="utf-8")
PY
  SINGLE_ID="$("${PYTHON_BIN}" -c 'import json,sys; print(json.load(open(sys.argv[1]))["snapshot_id"])' "$TMPDIR/$target-single-pick.json")"
  SINGLE_OFF="$("${PYTHON_BIN}" -c 'import json,sys; print(json.load(open(sys.argv[1]))["offset"])' "$TMPDIR/$target-single-pick.json")"
  check 0 'd["url"] == "https://example.org/single/1" and d["timestamp"] == "20261224000002" and d["offset"] == '"$SINGLE_OFF"' and d["snapshot_id"] == "'"$SINGLE_ID"'" and d["body"]["data"] == "<html>single 1</html>"' snapshot "$TMPDIR/single-member.warc.gz" --archive-id arc_SMOKE --snapshot-id "$SINGLE_ID" --json
  check 0 'd["url"] == "https://example.org/single/1" and d["offset"] == '"$SINGLE_OFF"'' snapshot "$TMPDIR/single-member.warc.gz" --offset "$SINGLE_OFF" --json
  check 0 '' index docs/sample-timemachine.wacz --format jsonl --archive-id arc_SMOKE -o "$TMPDIR/$target-wacz.jsonl"
  check 0 '' index "$TMPDIR/multi-member.wacz" --format jsonl --archive-id arc_SMOKE -o "$TMPDIR/$target-multi-wacz.jsonl"
  "${PYTHON_BIN}" - "$TMPDIR/$target-wacz.jsonl" "$TMPDIR/$target-wacz-pick.json" <<'PY'
import json, pathlib, sys
lines = [json.loads(l) for l in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines() if l.strip()]
assert len(lines) == 5, len(lines)
offs = [x["offset"] for x in lines]
assert offs == sorted(offs) and len(set(offs)) == 5
pick = next(x for x in lines if x["url"] == "https://moonbit-archive.org/index.html" and x["timestamp"] == "20261204080000")
assert pick["record_type"] == "response" and pick["filename"] == "timemachine-2026.warc.gz"
pathlib.Path(sys.argv[2]).write_text(json.dumps(pick), encoding="utf-8")
PY
  WACZ_ID="$("${PYTHON_BIN}" -c 'import json,sys; print(json.load(open(sys.argv[1]))["snapshot_id"])' "$TMPDIR/$target-wacz-pick.json")"
  WACZ_OFF="$("${PYTHON_BIN}" -c 'import json,sys; print(json.load(open(sys.argv[1]))["offset"])' "$TMPDIR/$target-wacz-pick.json")"
  check 0 'd["url"] == "https://moonbit-archive.org/index.html" and d["timestamp"] == "20261204080000" and d["offset"] == '"$WACZ_OFF"' and d["snapshot_id"] == "'"$WACZ_ID"'" and d["body"]["total_bytes"] == 1103' snapshot docs/sample-timemachine.wacz --archive-id arc_SMOKE --snapshot-id "$WACZ_ID" --json
  "${PYTHON_BIN}" - "$target" "$ROOT" "$TMPDIR" arc_SMOKE "$TMPDIR/$target-index.jsonl" "$TMPDIR/$target-single.jsonl" "$TMPDIR/$target-multi.jsonl" "$TMPDIR/$target-wacz.jsonl" "$TMPDIR/$target-multi-wacz.jsonl" <<'PY'
import gzip, hashlib, json, os, pathlib, re, subprocess, sys, zipfile
target, root, tmp, archive_id, plain_jsonl, single_jsonl, multi_jsonl, wacz_jsonl, multi_wacz_jsonl = sys.argv[1:10]
alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
def snapshot_id(aid, offset, length):
    v = int.from_bytes(hashlib.sha256(f"{aid}\0{offset}\0{length}".encode()).digest()[:16], "big") << 2
    return "snap_" + "".join(alphabet[(v >> (130 - 5 * (i + 1))) & 31] for i in range(26))
def parse_warc(data):
    out, pos = [], 0
    while pos < len(data):
        assert data[pos:pos + 5] == b"WARC/", f"bad WARC magic at {pos}"
        he = data.find(b"\r\n\r\n", pos)
        assert he >= 0, f"missing WARC header end at {pos}"
        lines = data[pos:he].decode("utf-8", "replace").split("\r\n")
        headers = {}
        for line in lines[1:]:
            if line:
                k, sep, v = line.partition(":")
                assert sep, f"bad WARC header line: {line}"
                headers[k.strip().lower()] = v.strip()
        cl = int(headers["content-length"])
        ps = he + 4
        pe = ps + cl
        re_ = pe + 4
        assert data[pe:re_] == b"\r\n\r\n", f"bad WARC record terminator at {pe}"
        out.append({"offset": pos, "length": re_ - pos, "headers": headers})
        pos = re_
    return out
def logical_records(entries):
    out, logical = [], 0
    for filename, data in entries:
        entry_off = 0
        for rec in parse_warc(data):
            assert rec["offset"] == entry_off, (filename, rec["offset"], entry_off)
            rec["logical_offset"] = logical
            rec["logical_length"] = rec["length"]
            rec["filename"] = filename
            logical += rec["length"]
            entry_off += rec["length"]
            out.append(rec)
    return out
def oracle_plain(path):
    return logical_records([(os.path.basename(path), pathlib.Path(path).read_bytes())])
def oracle_gz(path):
    return logical_records([(os.path.basename(path), gzip.decompress(pathlib.Path(path).read_bytes()))])
def oracle_wacz(path):
    entries = []
    with zipfile.ZipFile(path) as z:
        dp = json.loads(z.read("datapackage.json"))
        for res in dp["resources"]:
            p = res["path"]
            if not p.startswith("archive/"):
                continue
            raw = z.read(p)
            data = gzip.decompress(raw) if raw[:2] == b"\x1f\x8b" or p.lower().endswith(".gz") else raw
            entries.append((os.path.basename(p), data))
    return logical_records(entries)
def timestamp(headers):
    m = re.match(r"(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})", headers.get("warc-date", ""))
    return "".join(m.groups()) if m else ""
def check_jsonl(path, recs, aid=archive_id):
    got = [json.loads(l) for l in pathlib.Path(path).read_text(encoding="utf-8").splitlines() if l.strip()]
    assert len(got) == len(recs), (path, len(got), len(recs))
    for i, (g, r) in enumerate(zip(got, recs)):
        off, length = r["logical_offset"], r["logical_length"]
        assert g["offset"] == off, (path, i, g["offset"], off)
        assert g["length"] == length, (path, i, g["length"], length)
        assert g["snapshot_id"] == snapshot_id(aid, off, length), (path, i, g["snapshot_id"])
        assert g["url"] == r["headers"].get("warc-target-uri", ""), (path, i, g["url"])
        assert g["record_id"] == r["headers"].get("warc-record-id"), (path, i, g["record_id"])
        assert g["record_type"] == r["headers"].get("warc-type", "unknown"), (path, i, g["record_type"])
        assert g["timestamp"] == timestamp(r["headers"]), (path, i, g["timestamp"])
        assert g["filename"] == r["filename"], (path, i, g["filename"])
def run_snapshot(path, args):
    p = subprocess.run(["moon", "run", "cmd/moon-warc", "--target", target, "--", "snapshot", path, "--json", "--no-body"] + args, cwd=root, capture_output=True, text=True)
    assert p.returncode == 0, (path, args, p.returncode, p.stdout, p.stderr)
    return json.loads(p.stdout)
def check_snapshots(path, recs):
    for i, r in enumerate(recs):
        off, length = r["logical_offset"], r["logical_length"]
        sid = snapshot_id(archive_id, off, length)
        for args in (["--archive-id", archive_id, "--snapshot-id", sid], ["--archive-id", archive_id, "--offset", str(off), "--length", str(length)]):
            d = run_snapshot(path, args)
            assert d["archive_id"] == archive_id and d["body"] is None, (path, i, args)
            assert d["offset"] == off and d["length"] == length, (path, i, args, d["offset"], d["length"])
            assert d["snapshot_id"] == sid, (path, i, args, d["snapshot_id"])
            assert d["url"] == r["headers"].get("warc-target-uri", ""), (path, i, args, d["url"])
            assert d["record_id"] == r["headers"].get("warc-record-id"), (path, i, args, d["record_id"])
            assert d["record_type"] == r["headers"].get("warc-type", "unknown"), (path, i, args, d["record_type"])
            assert d["timestamp"] == timestamp(r["headers"]), (path, i, args, d["timestamp"])
for path, jsonl, oracle in [
    ("docs/sample-cli.warc", plain_jsonl, oracle_plain),
    (f"{tmp}/single-member.warc.gz", single_jsonl, oracle_gz),
    (f"{tmp}/multi-member.warc.gz", multi_jsonl, oracle_gz),
    ("docs/sample-timemachine.wacz", wacz_jsonl, oracle_wacz),
    (f"{tmp}/multi-member.wacz", multi_wacz_jsonl, oracle_wacz),
]:
    recs = oracle(path)
    check_jsonl(jsonl, recs)
    check_snapshots(path, recs)
check_jsonl(f"{tmp}/{target}-other.jsonl", oracle_gz(f"{tmp}/multi-member.warc.gz"), "other-archive")
print(f"oracle ok ({target})")
PY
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
  check 0 'd["url"] == "https://example.org/moonbit/warc.html" and d["timestamp"] == "20261224000002" and d["record_type"] == "response" and d["http_status"] == 200 and d["mime"] == "text/html" and d["offset"] == 765 and d["length"] == 1046 and d["body"]["encoding"] == "utf8" and d["body"]["bytes"] == 559 and d["body"]["total_bytes"] == 559 and d["body"]["truncated"] is False and d["body"]["decoded"] is True and d["body"]["content_encoding"] is None and "MoonBit WARC CLI Sample" in d["body"]["data"] and d["body"]["sha256"].startswith("sha256:")' snapshot docs/sample-cli.warc --url https://example.org/moonbit/warc.html --json
  check 0 'd["timestamp"] == "20261224000002" and d["offset"] == 765' snapshot docs/sample-cli.warc --url https://example.org/moonbit/warc.html --timestamp 20261224000002 --json
  check 0 'd["offset"] == 765 and d["length"] == 1046 and d["body"]["total_bytes"] == 559' snapshot docs/sample-cli.warc --offset 765 --json
  check 0 'd["body"]["bytes"] == 50 and d["body"]["total_bytes"] == 559 and d["body"]["truncated"] is True and d["body"]["data"] == "<!doctype html>\n<html><head><title>MoonBit WARC CL"' snapshot docs/sample-cli.warc --offset 765 --max-body-bytes 50 --json
  check 0 'd["body"]["encoding"] == "base64" and d["body"]["bytes"] == 16 and d["body"]["truncated"] is True and d["body"]["data"] == "PCFkb2N0eXBlIGh0bWw+Cg=="' snapshot docs/sample-cli.warc --offset 765 --body-encoding base64 --max-body-bytes 16 --json
  check 0 'd["url"] == "https://example.org/missing.html" and d["http_status"] == 404 and d["body"]["total_bytes"] == 167' snapshot docs/sample-cli.warc --url https://example.org/missing.html --json
  check 0 'd["url"] == "https://example.org/moonbit/warc.html" and d["body"]["total_bytes"] == 559' snapshot docs/sample-cli.warc.gz --url https://example.org/moonbit/warc.html --json
  check 0 'd["url"] == "https://moonbit-archive.org/index.html" and d["timestamp"] == "20261204080000" and d["http_status"] == 200 and d["body"]["total_bytes"] == 1103 and "MoonBit WARC Time Machine" in d["body"]["data"]' snapshot docs/sample-timemachine.wacz --url https://moonbit-archive.org/index.html --timestamp 20261204080000 --json
  check 0 'd["body"] is None' snapshot docs/sample-cli.warc --offset 765 --no-body --json
  check 0 'd["archive_id"] == "arc_SMOKE" and d["snapshot_id"].startswith("snap_") and d["offset"] == 765' snapshot docs/sample-cli.warc --archive-id arc_SMOKE --snapshot-id "$SNAP_ID" --json
  check 0 'd["record_type"] == "revisit" and d["http_status"] == 200 and d["mime"] == "text/html" and d["body"]["data"] == "revisit body" and d["url"] == "https://example.org/revisit"' snapshot "$TMPDIR/revisit.warc" --url https://example.org/revisit --json
  check 1 'd["ok"] is False and "error" in d' snapshot "$TMPDIR/revisit-unresolved.warc" --url https://example.org/revisit --json
  [ -n "$ERR" ] || { echo "ERROR: exit 1 JSON error missing stderr message" >&2; exit 1; }
  check 0 'len(d["headers"]["x-long"]) == 1024' snapshot "$TMPDIR/long-header.warc" --url https://example.org/longhdr --json
  check 0 'd["timestamp"] == "2026-02-30T00:00:00Z" and d["offset"] == 0 and d["body"]["data"] == "undated capture"' snapshot "$TMPDIR/bad-date.warc" --url https://example.org/bad-date --json
  check 0 'd["timestamp"] == "2026-02-30T00:00:00Z" and d["url"] == "https://example.org/bad-date" and d["body"]["encoding"] == "utf8"' snapshot "$TMPDIR/bad-date.warc" --offset 0 --body-encoding utf8 --json
  check 1 'd["ok"] is False and "not found" in d["error"]' snapshot "$TMPDIR/bad-date.warc" --url https://example.org/bad-date --timestamp 2026 --json
  check 1 'd["ok"] is False and "snapshot_id" in d["error"]' snapshot docs/sample-cli.warc --archive-id other-archive --snapshot-id "$SNAP_ID" --json
  check 1 'd["ok"] is False and "error" in d' snapshot docs/sample-cli.warc --url https://example.org/nope --json
  check 1 'd["ok"] is False and "error" in d' snapshot docs/sample-cli.warc --offset 999999 --json
  check 2 '' snapshot docs/sample-cli.warc --json
  check 2 '' snapshot docs/sample-cli.warc --url https://example.org/moonbit/warc.html --offset 765 --json
  check 2 '' snapshot docs/sample-cli.warc --url https://example.org/moonbit/warc.html --max-body-bytes 0 --json
  check 2 '' snapshot docs/sample-cli.warc --url https://example.org/moonbit/warc.html --body-encoding bogus --json
  check 2 '' snapshot "$TMPDIR/missing.warc" --url https://example.org/ --json
  check 0 'd["documents_in"] == 4 and d["documents_kept"] == 2 and d["documents_dropped"] == 2 and d["dropped"]["exact"] == 1 and d["dropped"]["simhash"] + d["dropped"]["minhash"] == 1 and len(d["clusters"]) == 2 and "mapping" not in d and d["clusters"][0]["size"] == 3 and d["clusters"][0]["kept_document"]["record_id"] == "doc1" and any(x["record_id"] == "doc2" and x["reason"] == "exact" for x in d["clusters"][0]["duplicates"])' dedup "$TMPDIR/dedup-corpus.jsonl" --method hybrid -o "$TMPDIR/$target-dedup.jsonl" --report "$TMPDIR/$target-dedup-report.json" --json
  "${PYTHON_BIN}" - "$TMPDIR/$target-dedup.jsonl" "$TMPDIR/$target-dedup-report.json" <<'PY'
import json, pathlib, sys
kept = [json.loads(l) for l in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines() if l.strip()]
assert [d["record_id"] for d in kept] == ["doc1", "doc4"], kept
report = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
assert report["schema"] == "moon-warc.dedup/1" and len(report["clusters"]) == 2 and len(report["mapping"]) == 4
PY
  check 0 'd["method"] == "simhash" and d["simhash_max_hamming"] == 0 and d["keep"] == "highest_quality" and d["documents_kept"] == 3 and d["dropped"]["simhash"] == 1 and d["clusters"] == [] and d["clusters_truncated"] is True and "mapping" not in d' dedup "$TMPDIR/dedup-corpus.jsonl" --method simhash --simhash-max-hamming 0 --keep highest_quality --preview-clusters 0 --max-documents 4 -o "$TMPDIR/$target-simhash.jsonl" --report "$TMPDIR/$target-simhash-report.json" --json
  "${PYTHON_BIN}" - "$TMPDIR/$target-simhash.jsonl" "$TMPDIR/$target-simhash-report.json" <<'PY'
import json, pathlib, sys
kept = [json.loads(line)["record_id"] for line in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines()]
report = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
assert report["clusters_truncated"] is False and len(report["clusters"]) == 3
assert kept == ["doc2", "doc3", "doc4"] == [m["record_id"] for m in report["mapping"] if m["kept"]]
dup, = [m for m in report["mapping"] if not m["kept"]]
assert (dup["record_id"], dup["kept_record_id"], dup["reason"], dup["distance"]) == ("doc1", "doc2", "simhash", 0)
PY
  check 0 'd["minhash_threshold"] == 1 and d["documents_kept"] == 3 and d["dropped"]["minhash"] == 1' dedup "$TMPDIR/dedup-corpus.jsonl" --method minhash --minhash-threshold 1 -o "$TMPDIR/$target-minhash-strict.jsonl" --report "$TMPDIR/$target-minhash-strict-report.json" --json
  check 1 'd["ok"] is False and "--max-documents" in d["error"]' dedup "$TMPDIR/dedup-corpus.jsonl" --method exact --max-documents 3 -o "$TMPDIR/x.jsonl" --report "$TMPDIR/x.json" --json
  check 0 'd["documents_kept"] == 3 and d["dropped"]["exact"] == 1 and d["dropped"]["simhash"] == 0 and d["dropped"]["minhash"] == 0' dedup "$TMPDIR/dedup-corpus.jsonl" --method exact -o "$TMPDIR/$target-dedup-exact.jsonl" --report "$TMPDIR/$target-dedup-exact-report.json" --json
  check 0 'd["documents_kept"] == 2 and d["dropped"]["minhash"] == 2' dedup "$TMPDIR/dedup-corpus.jsonl" --method minhash -o "$TMPDIR/$target-dedup-minhash.jsonl" --report "$TMPDIR/$target-dedup-minhash-report.json" --json
  check 0 'd["clusters"][0]["kept_document"]["record_id"] == "doc3" and any(x["record_id"] == "doc1" for x in d["clusters"][0]["duplicates"]) and "mapping" not in d' dedup "$TMPDIR/dedup-corpus.jsonl" --method hybrid --keep longest -o "$TMPDIR/$target-dedup-longest.jsonl" --report "$TMPDIR/$target-dedup-longest-report.json" --json
  check 0 'len(d["clusters"]) == 1 and d["clusters_truncated"] is True' dedup "$TMPDIR/dedup-corpus.jsonl" --method hybrid --preview-clusters 1 -o "$TMPDIR/$target-dedup-preview.jsonl" --report "$TMPDIR/$target-dedup-preview-report.json" --json
  check 0 'd["documents_in"] == 1 and d["documents_kept"] == 1 and d["documents_dropped"] == 0 and len(d["clusters"]) == 1 and d["clusters"][0]["size"] == 1 and d["clusters"][0]["duplicates"] == [] and "mapping" not in d' dedup "$TMPDIR/$target.jsonl" --method hybrid -o "$TMPDIR/$target-dedup-clean.jsonl" --report "$TMPDIR/$target-dedup-clean-report.json" --json
  check 0 'len(d["clusters"]) == 2 and d["clusters"][0]["cluster_id"] != d["clusters"][1]["cluster_id"] and "mapping" not in d' dedup "$TMPDIR/noids.jsonl" --method exact -o "$TMPDIR/$target-noids.jsonl" --report "$TMPDIR/$target-noids-report.json" --json
  check 0 'd["documents_in"] == 2000 and d["documents_kept"] == 1 and d["clusters_truncated"] is True and "mapping" not in d and d["clusters"][0]["size"] == 2000 and 0 < len(d["clusters"][0]["duplicates"]) < 1999' dedup "$TMPDIR/big-dedup-corpus.jsonl" --method exact -o "$TMPDIR/$target-big-dedup.jsonl" --report "$TMPDIR/$target-big-dedup-report.json" --json
  DEDUP_BYTES="$(printf '%s' "$OUT" | wc -c)"
  [ "$DEDUP_BYTES" -le 262144 ] || { echo "ERROR: dedup --json stdout exceeds 256 KiB ($DEDUP_BYTES bytes)" >&2; exit 1; }
  "${PYTHON_BIN}" - "$TMPDIR/$target-big-dedup-report.json" <<'PY'
import json, pathlib, sys
r = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
assert r["documents_in"] == 2000 and len(r["mapping"]) == 2000 and len(r["clusters"]) == 1
assert r["clusters_truncated"] is False and len(r["clusters"][0]["duplicates"]) == 1999
PY
  check 1 'd["ok"] is False and "error" in d' dedup "$TMPDIR/bad-corpus.jsonl" -o "$TMPDIR/x.jsonl" --report "$TMPDIR/x.json" --json
  check 2 '' dedup "$TMPDIR/dedup-corpus.jsonl" --method hybrid --json
  check 2 '' dedup "$TMPDIR/dedup-corpus.jsonl" --method hybrid -o "$TMPDIR/x.jsonl" --json
  check 2 '' dedup "$TMPDIR/dedup-corpus.jsonl" --method bogus -o "$TMPDIR/x.jsonl" --report "$TMPDIR/x.json" --json
  check 2 '' dedup "$TMPDIR/dedup-corpus.jsonl" --keep bogus -o "$TMPDIR/x.jsonl" --report "$TMPDIR/x.json" --json
  check 2 '' dedup "$TMPDIR/dedup-corpus.jsonl" --minhash-threshold 0.1 -o "$TMPDIR/x.jsonl" --report "$TMPDIR/x.json" --json
  check 2 '' dedup "$TMPDIR/dedup-corpus.jsonl" --simhash-max-hamming 17 -o "$TMPDIR/x.jsonl" --report "$TMPDIR/x.json" --json
  check 2 '' dedup "$TMPDIR/missing.jsonl" -o "$TMPDIR/x.jsonl" --report "$TMPDIR/x.json" --json
  check 0 'd["documents"] == 4 and d["total_chars"] == 1495 and d["languages"]["en"] == 4 and d["domains"][0]["domain"] == "example.org" and d["domains"][0]["documents"] == 2 and d["duplicates"]["exact_sha256"] == 1 and d["duplicates"]["simhash_near"] == 1 and d["duplicates"]["minhash_near"] == 2 and len(d["quality_histogram"]) == 5 and sum(b["count"] for b in d["quality_histogram"]) == 4 and d["link_density"] is None and d["encoding"] == "utf-8" and d["source"] == {"kind": "artifact"} and d["extraction"] is None and d["artifact"] is None and len(d["examples"]) == 4' quality "$TMPDIR/dedup-corpus.jsonl" --json
  check 0 'd["documents"] == 4 and len(d["examples"]) == 2 and d["examples"][0]["url"] == "https://example.org/a"' quality "$TMPDIR/dedup-corpus.jsonl" --preview-examples 2 --json
  check 0 'd["documents"] == 1 and d["total_chars"] == 418 and d["languages"]["en"] == 1 and d["domains"][0]["domain"] == "example.org" and d["duplicates"]["exact_sha256"] == 0 and d["examples"][0]["url"] == "https://example.org/moonbit/warc.html"' quality "$TMPDIR/$target.jsonl" --json
  check 0 'd["documents"] == 4 and d["examples"] == [] and d["warnings"] == []' quality "$TMPDIR/dedup-corpus.jsonl" --preview-examples 0 --max-documents 4 -o "$TMPDIR/$target-quality.json" --json
  "${PYTHON_BIN}" - "$TMPDIR/$target-quality.json" "$OUT" <<'PY'
import json, pathlib, sys
d = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
assert d == json.loads(sys.argv[2])
assert abs(d["quality_score"]["mean"] - 0.775) < 1e-9 and d["quality_score"]["p50"] == 0.8
assert [b["count"] for b in d["quality_histogram"]] == [0, 0, 0, 1, 3]
PY
  check 1 'd["ok"] is False and "--max-documents" in d["error"]' quality "$TMPDIR/dedup-corpus.jsonl" --max-documents 3 --json
  check 1 'd["ok"] is False and "error" in d' quality "$TMPDIR/bad-corpus.jsonl" --json
  check 2 '' quality --json
  check 2 '' quality "$TMPDIR/dedup-corpus.jsonl" --preview-examples 21 --json
  check 2 '' quality "$TMPDIR/dedup-corpus.jsonl" --max-documents 0 --json
  check 2 '' quality "$TMPDIR/missing.jsonl" --json
  check 0 'd["ok"] is True and d["dataset"]["format"] == "jsonl" and d["dataset"]["documents"] == 1 and d["dataset"]["parts"][0]["filename"] == "'"$target"'-dataset.jsonl" and d["dataset"]["manifest"]["schema"] == "moon-warc.dataset/1" and d["dataset"]["manifest"]["include_provenance"] is True and len(d["dataset"]["manifest"]["fields"]) == 17 and d["dataset"]["manifest"]["source"]["corpus_artifact_id"] == "art_SMOKE" and d["dataset"]["manifest"]["provenance"]["schema"] == "moon-warc.provenance/1" and d["dataset"]["manifest"]["provenance"]["content_trust"] == "untrusted" and d["dataset"]["manifest"]["provenance"]["inputs_hash"].startswith("sha256:")' export "$TMPDIR/$target.jsonl" --format jsonl --corpus-artifact-id art_SMOKE -o "$TMPDIR/$target-dataset.jsonl" --manifest "$TMPDIR/$target-manifest.json" --json
  "${PYTHON_BIN}" - "$TMPDIR/$target-dataset.jsonl" "$TMPDIR/$target-manifest.json" <<'PY'
import json, pathlib, sys
lines = [l for l in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines() if l.strip()]
assert len(lines) == 1, len(lines)
doc = json.loads(lines[0])
assert len(doc) == 18 and "_provenance" in doc, sorted(doc)
prov = doc["_provenance"]
assert prov["record_id"] == "<urn:uuid:cli-sample-0003>" and prov["url"] == "https://example.org/moonbit/warc.html"
assert prov["exported_at"].endswith("Z") and prov["tool_version"] and prov["archive_id"] is None and prov["corpus_artifact_id"] == "art_SMOKE"
manifest = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
assert manifest["schema"] == "moon-warc.dataset/1" and manifest["documents"] == 1
assert manifest["parts"][0]["sha256"].startswith("sha256:")
PY
  check 0 'd["dataset"]["format"] == "jsonl.gz" and d["dataset"]["manifest"]["fields"] == ["record_id", "url", "text"] and d["dataset"]["manifest"]["include_provenance"] is True and d["dataset"]["manifest"]["source"]["corpus_artifact_id"] == "art_SMOKE"' export "$TMPDIR/$target.jsonl" --format jsonl.gz --fields record_id,url,text --include-provenance --corpus-artifact-id art_SMOKE -o "$TMPDIR/$target-dataset.jsonl.gz" --manifest "$TMPDIR/$target-manifest-gz.json" --json
  "${PYTHON_BIN}" - "$TMPDIR/$target-dataset.jsonl.gz" "$TMPDIR/$target-manifest-gz.json" "$TMPDIR/$target.jsonl" <<'PY'
import gzip, hashlib, json, pathlib, sys
raw = pathlib.Path(sys.argv[1]).read_bytes()
lines = [l for l in gzip.decompress(raw).decode("utf-8").splitlines() if l.strip()]
assert len(lines) == 1, len(lines)
doc = json.loads(lines[0])
assert sorted(doc.keys()) == ["_provenance", "record_id", "text", "url"], sorted(doc.keys())
manifest = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
assert manifest["parts"][0]["sha256"] == "sha256:" + hashlib.sha256(raw).hexdigest()
input_sha = hashlib.sha256(pathlib.Path(sys.argv[3]).read_bytes()).hexdigest()
canonical = json.dumps({"archive_id": None, "archive_sha256": None, "corpus_artifact_id": "art_SMOKE", "fields": ["record_id", "url", "text"], "format": "jsonl.gz", "include_provenance": True, "input_sha256": input_sha, "max_bytes": 536870912, "max_documents": 100000, "name": "dataset", "split_bytes": None}, sort_keys=True, separators=(",", ":"))
assert manifest["provenance"]["inputs_hash"] == "sha256:" + hashlib.sha256(canonical.encode()).hexdigest()
PY
  check 0 'd["dataset"]["name"] == "smoke-dataset" and d["dataset"]["manifest"]["include_provenance"] is False and d["dataset"]["manifest"]["source"]["archive_id"] == "arc_SMOKE" and d["dataset"]["manifest"]["source"]["corpus_artifact_id"] == "art_SMOKE"' export "$TMPDIR/$target.jsonl" --format jsonl --no-provenance --name smoke-dataset --archive-id arc_SMOKE --archive-sha256 sha256:abc --corpus-artifact-id art_SMOKE -o "$TMPDIR/$target-noprov.jsonl" --manifest "$TMPDIR/$target-noprov-manifest.json" --json
  "${PYTHON_BIN}" - "$TMPDIR/$target-noprov.jsonl" "$TMPDIR/$target-noprov-manifest.json" "$OUT" <<'PY'
import hashlib, json, pathlib, sys
path = pathlib.Path(sys.argv[1])
data = path.read_bytes()
doc = json.loads(data)
assert "_provenance" not in doc and len(doc) == 17, sorted(doc)
manifest = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
summary = json.loads(sys.argv[3])
assert summary["ok"] is True and summary["manifest_path"] == sys.argv[2]
assert manifest == summary["dataset"]["manifest"] and manifest["include_provenance"] is False
assert manifest["schema"] == "moon-warc.dataset/1" and sorted(manifest["fields"]) == sorted(doc)
assert manifest["provenance"]["schema"] == "moon-warc.provenance/1"
for key in ("archive_id", "archive_sha256"):
    assert manifest["source"][key] and manifest["source"][key] == manifest["provenance"][key]
part, = manifest["parts"]
assert part["filename"] == path.name and part["documents"] == manifest["documents"] == 1
assert part["size_bytes"] == manifest["bytes"] == len(data)
assert part["sha256"] == "sha256:" + hashlib.sha256(data).hexdigest()
PY
  check 1 'd["ok"] is False and "--max-documents" in d["error"]' export "$TMPDIR/dedup-corpus.jsonl" --max-documents 3 --corpus-artifact-id test-corpus -o "$TMPDIR/x.jsonl" --manifest "$TMPDIR/m.json" --json
  check 1 'd["ok"] is False and "--max-bytes" in d["error"]' export "$TMPDIR/$target.jsonl" --max-bytes 1 --corpus-artifact-id test-corpus -o "$TMPDIR/x.jsonl" --manifest "$TMPDIR/m.json" --json
  check 0 'd["dataset"]["documents"] == 2 and len(d["dataset"]["parts"]) == 2 and d["dataset"]["parts"][0]["filename"] == "part-00001.jsonl" and d["dataset"]["parts"][1]["filename"] == "part-00002.jsonl" and all(p["size_bytes"] <= 1048576 for p in d["dataset"]["parts"]) and sum(p["documents"] for p in d["dataset"]["parts"]) == 2' export "$TMPDIR/big-corpus.jsonl" --format jsonl --split-bytes 1048576 --corpus-artifact-id art_SMOKE -o "$TMPDIR/$target-split" --manifest "$TMPDIR/$target-split-manifest.json" --json
  [ -s "$TMPDIR/$target-split/part-00001.jsonl" ] && [ -s "$TMPDIR/$target-split/part-00002.jsonl" ] || { echo "ERROR: split export parts missing" >&2; exit 1; }
  mkdir -p "$TMPDIR/$target-det-a" "$TMPDIR/$target-det-b"
  check 0 '' export "$TMPDIR/$target.jsonl" --format jsonl.gz --corpus-artifact-id art_SMOKE -o "$TMPDIR/$target-det-a/out.jsonl.gz" --manifest "$TMPDIR/$target-det-a/manifest.json" --json
  check 0 '' export "$TMPDIR/$target.jsonl" --format jsonl.gz --corpus-artifact-id art_SMOKE -o "$TMPDIR/$target-det-b/out.jsonl.gz" --manifest "$TMPDIR/$target-det-b/manifest.json" --json
  cmp "$TMPDIR/$target-det-a/out.jsonl.gz" "$TMPDIR/$target-det-b/out.jsonl.gz" || { echo "ERROR: repeated export part bytes differ" >&2; exit 1; }
  cmp "$TMPDIR/$target-det-a/manifest.json" "$TMPDIR/$target-det-b/manifest.json" || { echo "ERROR: repeated export manifest bytes differ" >&2; exit 1; }
  check 1 'd["ok"] is False and "error" in d' export "$TMPDIR/bad-corpus.jsonl" --format jsonl --corpus-artifact-id art_SMOKE -o "$TMPDIR/$target-bad.jsonl" --manifest "$TMPDIR/$target-bad-manifest.json" --json
  check 2 '' export "$TMPDIR/$target.jsonl" --format jsonl --corpus-artifact-id art_SMOKE --json
  check 2 '' export "$TMPDIR/$target.jsonl" --format jsonl --corpus-artifact-id art_SMOKE -o "$TMPDIR/x" --json
  check 2 '' export "$TMPDIR/$target.jsonl" --format jsonl -o "$TMPDIR/x" --manifest "$TMPDIR/m.json" --json
  printf '%s' "$ERR" | grep -q "corpus-artifact-id" || { echo "ERROR: export missing corpus-artifact-id message: $ERR" >&2; exit 1; }
  check 2 '' export "$TMPDIR/$target.jsonl" --format bogus --corpus-artifact-id art_SMOKE -o "$TMPDIR/x" --manifest "$TMPDIR/m.json" --json
  check 2 '' export "$TMPDIR/$target.jsonl" --format jsonl --fields bogus --corpus-artifact-id art_SMOKE -o "$TMPDIR/x" --manifest "$TMPDIR/m.json" --json
  check 2 '' export "$TMPDIR/$target.jsonl" --format jsonl --split-bytes 100 --corpus-artifact-id art_SMOKE -o "$TMPDIR/x" --manifest "$TMPDIR/m.json" --json
  check 2 '' export "$TMPDIR/$target.jsonl" --format jsonl --name "bad name" --corpus-artifact-id art_SMOKE -o "$TMPDIR/x" --manifest "$TMPDIR/m.json" --json
  check 2 '' export "$TMPDIR/missing.jsonl" --format jsonl --corpus-artifact-id art_SMOKE -o "$TMPDIR/x" --manifest "$TMPDIR/m.json" --json
  check 0 '' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract-text.jsonl"
  grep -q '^Extracted: 6 document(s) from 14 record(s)' <<< "$OUT" || { echo "ERROR: extract text summary missing: $OUT" >&2; exit 1; }
  grep -q 'Dropped: non_html=4 http_status=1 too_short=1 low_quality=1 language=0 exact_dup=0 near_dup=0 unsupported_encoding=1' <<< "$OUT" || { echo "ERROR: extract text dropped summary missing: $OUT" >&2; exit 1; }
  check 0 'd["ok"] is True and d["format"] == "jsonl" and d["records"] == 14 and d["html_candidates"] == 9 and d["kept_documents"] == 6 and d["dropped"] == {"non_html": 4, "http_status": 1, "too_short": 1, "low_quality": 1, "language": 0, "exact_dup": 0, "near_dup": 0, "unsupported_encoding": 1} and d["total_input_bytes"] == 6739 and d["total_output_chars"] == 2178 and d["languages"] == {"en": 5, "zh": 1} and d["jsonl_bytes"] == 5394' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract.jsonl" --json
  "${PYTHON_BIN}" - "$TMPDIR/$target-extract.jsonl" <<'PY'
import json, pathlib, sys
docs = [json.loads(l) for l in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines() if l.strip()]
assert [d["record_id"] for d in docs] == ["<urn:uuid:d1>", "<urn:uuid:d2>", "<urn:uuid:d3>", "<urn:uuid:d4>", "<urn:uuid:zh1>", "<urn:uuid:gz1>"], [d["record_id"] for d in docs]
assert docs[0]["url"] == "https://example.org/a" and docs[0]["language"] == "en" and "MoonBit is a modern programming language" in docs[0]["text"]
assert docs[4]["language"] == "zh" and "MoonBit 是一门" in docs[4]["text"]
assert docs[5]["language"] == "en" and "Gzip encoded archival documents" in docs[5]["text"]
assert len(docs[0]) == 17 and docs[0]["title"] is None and len(docs[0]["content_sha256"]) == 64 and len(docs[0]["simhash"]) == 16
PY
  check 0 'd["kept_documents"] == 5 and d["dropped"]["exact_dup"] == 1 and d["dropped"]["near_dup"] == 0' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract-exact.jsonl" --dedup exact --json
  check 0 'd["kept_documents"] == 5 and d["dropped"]["exact_dup"] == 0 and d["dropped"]["near_dup"] == 1' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract-simhash.jsonl" --dedup simhash --json
  check 0 'd["kept_documents"] == 4 and d["dropped"]["exact_dup"] == 0 and d["dropped"]["near_dup"] == 2' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract-minhash.jsonl" --dedup minhash --json
  check 0 'd["kept_documents"] == 4 and d["dropped"]["exact_dup"] == 1 and d["dropped"]["near_dup"] == 1' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract-hybrid.jsonl" --dedup hybrid --json
  "${PYTHON_BIN}" - "$TMPDIR/$target-extract-hybrid.jsonl" <<'PY'
import json, pathlib, sys
docs = [json.loads(l) for l in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines() if l.strip()]
assert [d["record_id"] for d in docs] == ["<urn:uuid:d1>", "<urn:uuid:d4>", "<urn:uuid:zh1>", "<urn:uuid:gz1>"], [d["record_id"] for d in docs]
PY
  check 0 'd["kept_documents"] == 3 and d["dropped"]["non_html"] == 3 and d["dropped"]["http_status"] == 1 and d["dropped"]["too_short"] == 1 and d["dropped"]["low_quality"] == 1 and d["dropped"]["unsupported_encoding"] == 1' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract-prefix.jsonl" --url-prefix https://example.org/ --json
  check 0 'd["kept_documents"] == 2 and d["html_candidates"] == 2 and d["dropped"]["non_html"] == 0 and d["dropped"]["http_status"] == 0' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract-date.jsonl" --from 20260102 --to 20260103 --json
  check 0 'd["kept_documents"] == 1 and d["dropped"]["non_html"] == 13' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract-xhtml.jsonl" --mime application/xhtml+xml --json
  check 0 'd["kept_documents"] == 6 and d["dropped"]["non_html"] == 4 and d["total_input_bytes"] == 7392' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract-textstar.jsonl" --mime 'text/*' --json
  check 0 'd["kept_documents"] == 1 and d["dropped"]["language"] == 6 and d["languages"] == {"zh": 1}' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract-zh.jsonl" --allowed-languages zh --json
  check 0 'd["kept_documents"] == 1 and d["dropped"]["http_status"] == 9' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract-404.jsonl" --status-min 400 --status-max 499 --json
  check 0 'd["ok"] is True and d["records"] == 5 and d["html_candidates"] == d["kept_documents"] == 2 and d["dropped"]["http_status"] == 2 and d["dropped"]["non_html"] == 1' extract "$TMPDIR/extract-status.warc" -o "$TMPDIR/$target-status.jsonl" --mime application/xhtml+xml --status-min 404 --status-max 405 --json
  "${PYTHON_BIN}" - "$TMPDIR/$target-status.jsonl" <<'PY'
import json, pathlib, sys
docs = [json.loads(line) for line in pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").splitlines()]
assert [doc["url"] for doc in docs] == ["https://example.org/404", "https://example.org/405"]
PY
  check 0 'd["kept_documents"] == 0 and d["dropped"]["too_short"] == 8 and d["dropped"]["unsupported_encoding"] == 1 and d["jsonl_bytes"] == 0' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract-min.jsonl" --min-chars 500 --json
  check 0 'd["records"] == 4 and d["html_candidates"] == 2 and d["kept_documents"] == 2' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract-maxdocs.jsonl" --max-docs 2 --json
  check 0 'd["kept_documents"] == 0 and d["dropped"]["too_short"] == 8' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract-body.jsonl" --max-body-bytes 100 --json
  check 0 'd["kept_documents"] == 1 and d["dropped"]["too_short"] == 1' extract "$TMPDIR/extract-long.warc" -o "$TMPDIR/$target-extract-long.jsonl" --json
  check 0 'd["kept_documents"] == 0 and d["dropped"]["low_quality"] == 1 and d["dropped"]["too_short"] == 1' extract "$TMPDIR/extract-long.warc" -o "$TMPDIR/$target-extract-maxchars.jsonl" --max-chars 1000 --json
  check 0 'd["kept_documents"] == 1 and d["dropped"]["too_short"] == 1' extract "$TMPDIR/extract-long.warc" -o "$TMPDIR/$target-extract-minchars.jsonl" --min-chars 1000 --json
  check 0 'd["kept_documents"] == 1' extract "$TMPDIR/extract-frac.warc" -o "$TMPDIR/$target-extract-frac.jsonl" --from 20260101000000001 --json
  check 0 'd["kept_documents"] == 0' extract "$TMPDIR/extract-frac.warc" -o "$TMPDIR/$target-extract-frac.jsonl" --from 20260101000000600 --json
  check 0 'd["kept_documents"] == 0' extract "$TMPDIR/extract-frac.warc" -o "$TMPDIR/$target-extract-frac.jsonl" --to 20260101000000499 --json
  check 0 'd["kept_documents"] == 1' extract "$TMPDIR/extract-frac.warc" -o "$TMPDIR/$target-extract-frac.jsonl" --to 20260101000000500 --json
  check 0 'd["format"] == "jsonl.gz" and d["kept_documents"] == 6 and d["jsonl_bytes"] > 0' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/$target-extract.jsonl.gz" --artifact-format jsonl.gz --json
  "${PYTHON_BIN}" - "$TMPDIR/$target-extract.jsonl.gz" "$TMPDIR/$target-extract.jsonl" <<'PY'
import gzip, pathlib, sys
raw = pathlib.Path(sys.argv[1]).read_bytes()
assert raw[:2] == b"\x1f\x8b", raw[:2]
assert gzip.decompress(raw) == pathlib.Path(sys.argv[2]).read_bytes()
PY
  check 0 'd["records"] == 0 and d["kept_documents"] == 0 and d["jsonl_bytes"] == 0' extract "$TMPDIR/extract-empty.warc" -o "$TMPDIR/$target-extract-empty.jsonl" --json
  check 0 'd["documents"] == d["total_chars"] == 0 and d["quality_score"]["mean"] == 0 and d["languages"] == {} and d["examples"] == [] and len(d["warnings"]) == 1' quality "$TMPDIR/$target-extract-empty.jsonl" --json
  check 0 'd["records"] == 4 and d["html_candidates"] == 1 and d["kept_documents"] == 1 and d["languages"] == {"en": 1} and d["jsonl_bytes"] == 940' extract docs/sample-cli.warc -o "$TMPDIR/$target-extract-sample.jsonl" --json
  check 0 'd["records"] == 4 and d["kept_documents"] == 1 and d["jsonl_bytes"] == 939' extract docs/sample-cli.warc.gz -o "$TMPDIR/$target-extract-sample-gz.jsonl" --json
  check 0 'd["records"] == 5 and d["html_candidates"] == 3 and d["kept_documents"] == 3 and d["languages"] == {"en": 2, "zh": 1} and d["jsonl_bytes"] == 3129' extract docs/sample-timemachine.wacz -o "$TMPDIR/$target-extract-sample-wacz.jsonl" --json
  check 2 '' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/x.jsonl" --dedup bogus --json
  printf '%s' "$ERR" | grep -q -- "--dedup must be" || { echo "ERROR: extract dedup message missing: $ERR" >&2; exit 1; }
  check 2 '' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/x.jsonl" --min-chars 100001 --json
  check 2 '' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/x.jsonl" --max-chars 999 --json
  check 2 '' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/x.jsonl" --min-chars 2000 --max-chars 1000 --json
  check 2 '' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/x.jsonl" --max-docs 0 --json
  check 2 '' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/x.jsonl" --max-body-bytes 16777217 --json
  check 2 '' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/x.jsonl" --artifact-format bogus --json
  check 2 '' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/x.jsonl" --status-min 300 --status-max 200 --json
  check 2 '' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/x.jsonl" --mime "" --json
  check 2 '' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/x.jsonl" --from 2026-01-01 --json
  check 2 '' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/x.jsonl" --allowed-languages "$("${PYTHON_BIN}" -c 'print("a"*17)')" --json
  check 2 '' extract "$TMPDIR/extract-fixture.warc" --json
  check 2 '' extract "$TMPDIR/missing.warc" -o "$TMPDIR/x.jsonl" --json
  check 1 'd["ok"] is False and "error" in d' extract "$TMPDIR/unknown.bin" -o "$TMPDIR/x.jsonl" --json
  check 1 'd["ok"] is False and "error" in d' extract "$TMPDIR/extract-corrupt.warc" -o "$TMPDIR/x.jsonl" --json
  check 2 '' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/x.jsonl" --method exact --json
  check 2 '' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/x.jsonl" extra --json
  check 0 'd["kept_documents"] == 6' extract "$TMPDIR/extract-fixture.warc" -o "$TMPDIR/x.jsonl" --mime text/html --status-min 200 --status-max 299 --json
  check 2 '' dedup "$TMPDIR/dedup-corpus.jsonl" --method exact --mime text/html -o "$TMPDIR/x.jsonl" --report "$TMPDIR/x.json" --json
  check 2 '' quality "$TMPDIR/dedup-corpus.jsonl" --status-min 200 --json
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
