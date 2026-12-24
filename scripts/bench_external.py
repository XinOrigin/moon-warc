#!/usr/bin/env python3
"""External baseline benchmarks for XinOrigin/moon_warc on a real .warc.gz file.

Compares moon-warc (native CLI + a temporary MoonBit probe), warcio 1.8.2, and
FastWARC 2.1.0 on the same file, measuring wall time, CPU time, and peak RSS
(Linux os.wait4 rusage). Also measures compression ratio (moon-warc vs CPython
gzip) and per-package microbenchmarks (gzip/digest/corpus).

Usage:
    python3 scripts/bench_external.py --warc /path/to/segment.warc.gz
    python3 scripts/bench_external.py --warc segment.warc.gz --repeats 3 --json-out out.json
    python3 scripts/bench_external.py --warc segment.warc.gz --memory-scale
    python3 scripts/bench_external.py --warc segment.warc.gz --skip-micro

The real WARC used for the v0.8.7 report is a 31,570,000-byte prefix of the
Common Crawl segment
CC-MAIN-20250911014741-20250911044741-00156.warc.gz
(SHA-256 fee4856d4ac4ecfaa781d9659e6e7f18674045fd88deb3eb43d9e7ab2f15d106,
11,668 records, 140,436,981 payload bytes).

Optional dependencies: warcio==1.8.2 and fastwarc==2.1.0 (pip install --user).
"""

from __future__ import annotations

import argparse
import atexit
import base64
import gzip
import hashlib
import json
import os
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
PROBE_PKG = "_bench_ext_probe"
MICRO_PKG = "_bench_ext_micro"

PROBE_FILES = {
    "moon.pkg": 'import {\n  "XinOrigin/moon_warc" @warc,\n  "XinOrigin/moon_warc/digest" @digest,\n  "XinOrigin/moon_warc/gzip" @gzip,\n  "moonbitlang/core/bench" @bench,\n  "moonbitlang/core/env" @env,\n  "moonbitlang/core/async/fs" @fs,\n  "moonbitlang/core/string" @string,\n}\n\npkgtype(kind: "executable")\n',
    "main.mbt": 'async fn read_all(path : String) -> Bytes {\n  try {\n    @fs.read_binary(path)\n  } catch {\n    _ => {\n      eprintln("read failed: " + path)\n      @env.exit(2)\n      b""\n    }\n  }\n}\n\nasync fn write_all(path : String, data : Bytes) -> Unit {\n  try {\n    @fs.write_binary(path, data)\n  } catch {\n    _ => {\n      eprintln("write failed: " + path)\n      @env.exit(2)\n    }\n  }\n}\n\nfn report(stage : String, us : Double, bytes : Int64) -> Unit {\n  let mb = bytes.to_double() / 1048576.0\n  let secs = us / 1000000.0\n  let rate = if secs > 0.0 { mb / secs } else { 0.0 }\n  println(\n    "STAGE|" +\n    stage +\n    "|us=" +\n    us.to_string() +\n    "|bytes=" +\n    bytes.to_string() +\n    "|mib_s=" +\n    rate.to_string(),\n  )\n}\n\nasync fn cmd_stats(path : String) -> Unit {\n  let t_read = @bench.monotonic_clock_start()\n  let raw = read_all(path)\n  let us_read = @bench.monotonic_clock_end(t_read)\n  report("read_file", us_read, raw.length().to_int64())\n  let t_parse = @bench.monotonic_clock_start()\n  let records = match @warc.parse_archive_gz(raw) {\n    Ok(r) => r\n    Err(_) => {\n      eprintln("parse_archive_gz failed")\n      @env.exit(1)\n      []\n    }\n  }\n  let us_parse = @bench.monotonic_clock_end(t_parse)\n  report("parse_archive_gz", us_parse, raw.length().to_int64())\n  println("RECORDS|" + records.length().to_string())\n  let mut scanned = 0L\n  let t_scan = @bench.monotonic_clock_start()\n  match @warc.scan_archive_gz(raw, fn(_r) { scanned = scanned + 1L }) {\n    Ok(_) => ()\n    Err(_) => {\n      eprintln("scan_archive_gz failed")\n      @env.exit(1)\n    }\n  }\n  let us_scan = @bench.monotonic_clock_end(t_scan)\n  report("scan_archive_gz", us_scan, raw.length().to_int64())\n  println("SCANNED|" + scanned.to_string())\n  let t_val = @bench.monotonic_clock_start()\n  let val_report = @warc.validate_archive(records)\n  let us_val = @bench.monotonic_clock_end(t_val)\n  report("validate_archive", us_val, raw.length().to_int64())\n  println("VALID|" + val_report.is_valid().to_string())\n  let t_idx = @bench.monotonic_clock_start()\n  let idx = @warc.build_cdxj_index(records, filename="bench.warc.gz")\n  let us_idx = @bench.monotonic_clock_end(t_idx)\n  report("build_cdxj_index", us_idx, raw.length().to_int64())\n  println("INDEX_LEN|" + idx.length().to_string())\n  let t_dm = @bench.monotonic_clock_start()\n  let members = match @gzip.decompress_members(raw) {\n    Ok(m) => m\n    Err(_) => {\n      eprintln("decompress_members failed")\n      @env.exit(1)\n      []\n    }\n  }\n  let us_dm = @bench.monotonic_clock_end(t_dm)\n  let mut total_uncompressed = 0L\n  for m in members {\n    total_uncompressed = total_uncompressed + m.uncompressed.length().to_int64()\n  }\n  report("gzip_decompress_members", us_dm, total_uncompressed)\n  println("MEMBERS|" + members.length().to_string())\n  let mut scanned_out = 0L\n  let t_sm = @bench.monotonic_clock_start()\n  match @gzip.scan_members(raw, fn(m) {\n    scanned_out = scanned_out + m.uncompressed.length().to_int64()\n  }) {\n    Ok(_) => ()\n    Err(_) => {\n      eprintln("scan_members failed")\n      @env.exit(1)\n    }\n  }\n  let us_sm = @bench.monotonic_clock_end(t_sm)\n  report("gzip_scan_members", us_sm, scanned_out)\n  let t_plain = @bench.monotonic_clock_start()\n  let plain = @warc.encode_archive(records)\n  let us_plain = @bench.monotonic_clock_end(t_plain)\n  report("encode_archive_plain", us_plain, plain.length().to_int64())\n  let t_sha1 = @bench.monotonic_clock_start()\n  let d1 = @digest.sha1(plain)\n  let us_sha1 = @bench.monotonic_clock_end(t_sha1)\n  report("sha1_plain", us_sha1, plain.length().to_int64())\n  println("SHA1_LEN|" + d1.length().to_string())\n  let t_sha256 = @bench.monotonic_clock_start()\n  let d256 = @digest.sha256(plain)\n  let us_sha256 = @bench.monotonic_clock_end(t_sha256)\n  report("sha256_plain", us_sha256, plain.length().to_int64())\n  println("SHA256_LEN|" + d256.length().to_string())\n  let t_pp = @bench.monotonic_clock_start()\n  let plain_recs = match @warc.parse_archive(plain) {\n    Ok(r) => r\n    Err(_) => {\n      eprintln("parse_archive failed")\n      @env.exit(1)\n      []\n    }\n  }\n  let us_pp = @bench.monotonic_clock_end(t_pp)\n  report("parse_archive_plain", us_pp, plain.length().to_int64())\n  println("PLAIN_RECORDS|" + plain_recs.length().to_string())\n}\n\nasync fn cmd_extract(path : String, out : String, max_records : Int32) -> Unit {\n  let raw = read_all(path)\n  let records = match @warc.parse_archive_gz(raw) {\n    Ok(r) => r\n    Err(_) => {\n      eprintln("parse_archive_gz failed")\n      @env.exit(1)\n      []\n    }\n  }\n  let n = if records.length() < max_records {\n    records.length()\n  } else {\n    max_records\n  }\n  let subset = records[:n].to_owned()\n  let plain = @warc.encode_archive(subset)\n  write_all(out, plain)\n  println(\n    "EXTRACT|records=" +\n    n.to_string() +\n    "|plain_bytes=" +\n    plain.length().to_string(),\n  )\n}\n\nasync fn cmd_encode(path : String) -> Unit {\n  let plain = read_all(path)\n  let records = match @warc.parse_archive(plain) {\n    Ok(r) => r\n    Err(_) => {\n      eprintln("parse_archive failed")\n      @env.exit(1)\n      []\n    }\n  }\n  println(\n    "ENCODE|records=" +\n    records.length().to_string() +\n    "|plain_bytes=" +\n    plain.length().to_string(),\n  )\n  for level in [1, 6, 9] {\n    let t0 = @bench.monotonic_clock_start()\n    let gz = @warc.encode_archive_gz(records, level=level)\n    let us = @bench.monotonic_clock_end(t0)\n    println(\n      "ENCODE_GZ|level=" +\n      level.to_string() +\n      "|gz_bytes=" +\n      gz.length().to_string() +\n      "|us=" +\n      us.to_string(),\n    )\n  }\n}\n\nasync fn main {\n  let args = @env.args()\n  if args.length() < 3 {\n    eprintln("usage: probe <stats|extract|encode> ...")\n    @env.exit(2)\n  }\n  match args[1] {\n    "stats" => cmd_stats(args[2])\n    "extract" => {\n      if args.length() < 5 {\n        eprintln("usage: probe extract <in.warc.gz> <out.warc> <max_records>")\n        @env.exit(2)\n      }\n      let n = try {\n        @string.parse_int(args[4])\n      } catch {\n        _ => 400\n      }\n      cmd_extract(args[2], args[3], n)\n    }\n    "encode" => cmd_encode(args[2])\n    _ => {\n      eprintln("unknown command: " + args[1])\n      @env.exit(2)\n    }\n  }\n}\n',
}

MICRO_FILES = {
    "moon.pkg": 'import {\n  "XinOrigin/moon_warc/gzip" @gzip,\n  "XinOrigin/moon_warc/digest" @digest,\n  "XinOrigin/moon_warc/corpus" @corpus,\n  "moonbitlang/core/encoding/utf8" @utf8,\n}\n\nimport {\n  "moonbitlang/core/bench",\n} for "test"\n',
    "bench_test.mbt": 'fn make_html() -> Bytes {\n  let sb = StringBuilder::new()\n  sb.write_string(\n    "<!doctype html><html><head><title>Benchmark Page</title></head><body><article>",\n  )\n  for i in 0..<160 {\n    sb.write_string(\n      "<h2>Section " +\n      i.to_string() +\n      "</h2><p>ISO 28500 WARC archives store web captures for replay and corpus extraction. This paragraph is repeated benchmark text with entities &amp; punctuation, numbers " +\n      i.to_string() +\n      ", and enough entropy to exercise the HTML cleaner and tokenizer.</p><ul><li>alpha</li><li>beta</li><li>gamma</li></ul>",\n    )\n  }\n  sb.write_string("</article></body></html>")\n  @utf8.encode(sb.to_string())\n}\n\nfn make_text() -> String {\n  let sb = StringBuilder::new()\n  for i in 0..<120 {\n    sb.write_string(\n      "The quick brown fox jumps over the lazy dog near the river bank while archival crawlers capture web pages for long term preservation and research replay. ",\n    )\n    sb.write_string(i.to_string())\n    sb.write_string(" ")\n  }\n  sb.to_string()\n}\n\ntest "bench: gzip inflate 48,522 B HTML" (b : @bench.T) {\n  let html = make_html()\n  let gz = @gzip.compress(html, level=6)\n  b.bench(fn() { b.keep(@gzip.decompress(gz)) })\n}\n\ntest "bench: gzip deflate 48,522 B HTML (level 6)" (b : @bench.T) {\n  let html = make_html()\n  b.bench(fn() { b.keep(@gzip.compress(html, level=6)) })\n}\n\ntest "bench: sha256 48,522 B buffer" (b : @bench.T) {\n  let html = make_html()\n  b.bench(fn() { b.keep(@digest.sha256(html)) })\n}\n\ntest "bench: sha1 48,522 B buffer" (b : @bench.T) {\n  let html = make_html()\n  b.bench(fn() { b.keep(@digest.sha1(html)) })\n}\n\ntest "bench: md5 48,522 B buffer" (b : @bench.T) {\n  let html = make_html()\n  b.bench(fn() { b.keep(@digest.md5(html)) })\n}\n\ntest "bench: corpus extract_html_text 48,522 B HTML" (b : @bench.T) {\n  let html = make_html()\n  b.bench(fn() { b.keep(@corpus.extract_html_text(html)) })\n}\n\ntest "bench: corpus simhash64 18,850 B text" (b : @bench.T) {\n  let text = make_text()\n  b.bench(fn() { b.keep(@corpus.simhash64(text)) })\n}\n\ntest "bench: corpus minhash_signature 18,850 B text" (b : @bench.T) {\n  let text = make_text()\n  b.bench(fn() { b.keep(@corpus.minhash_signature(text)) })\n}\n',
}


def moon_env() -> dict[str, str]:
    env = os.environ.copy()
    moon = shutil.which("moon")
    if moon:
        moon_bin = str(Path(moon).resolve().parent)
        parts = env.get("PATH", "").split(os.pathsep) if env.get("PATH") else []
        if moon_bin not in parts:
            env["PATH"] = moon_bin + os.pathsep + env.get("PATH", "")
        env.setdefault("MOON_HOME", str(Path(moon_bin).parent))
    return env


def materialize(name: str, files: dict[str, str]) -> Path:
    d = REPO_ROOT / name
    d.mkdir(parents=True, exist_ok=True)
    for fn, content in files.items():
        (d / fn).write_text(content, encoding="utf-8")
    return d


def cleanup() -> None:
    shutil.rmtree(REPO_ROOT / PROBE_PKG, ignore_errors=True)
    shutil.rmtree(REPO_ROOT / MICRO_PKG, ignore_errors=True)


RSS_HELPER = r"""
import os, sys, json, time
out_path, err_path = sys.argv[1], sys.argv[2]
cmd = sys.argv[3:]
out_fd = os.open(out_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
err_fd = os.open(err_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
fa = [(os.POSIX_SPAWN_DUP2, out_fd, 1), (os.POSIX_SPAWN_DUP2, err_fd, 2)]
t0 = time.perf_counter()
pid = os.posix_spawnp(cmd[0], cmd, os.environ, file_actions=fa)
os.close(out_fd)
os.close(err_fd)
_, status, ru = os.wait4(pid, 0)
print(json.dumps({
    "wall_s": time.perf_counter() - t0,
    "cpu_s": ru.ru_utime + ru.ru_stime,
    "user_s": ru.ru_utime,
    "sys_s": ru.ru_stime,
    "maxrss_kb": ru.ru_maxrss,
    "exit_code": os.waitstatus_to_exitcode(status),
}))
"""


def run_measured(cmd: list[str], cwd: Path | None = None, env: dict[str, str] | None = None) -> dict:
    """Run one command via a tiny helper process so peak RSS is not floored by this Python process."""
    with tempfile.TemporaryDirectory() as td:
        out_path = os.path.join(td, "out")
        err_path = os.path.join(td, "err")
        helper = os.path.join(td, "rss_helper.py")
        Path(helper).write_text(RSS_HELPER, encoding="utf-8")
        proc = subprocess.run(
            [sys.executable, "-S", helper, out_path, err_path, *cmd],
            cwd=str(cwd) if cwd else None,
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode != 0:
            raise RuntimeError(f"rss helper failed: {proc.stderr[-400:]}")
        stats = json.loads(proc.stdout.strip().splitlines()[-1])
        out = Path(out_path).read_text(encoding="utf-8", errors="replace") if os.path.exists(out_path) else ""
        err = Path(err_path).read_text(encoding="utf-8", errors="replace") if os.path.exists(err_path) else ""
    return {
        "cmd": cmd,
        "wall_s": stats["wall_s"],
        "cpu_s": stats["cpu_s"],
        "user_s": stats["user_s"],
        "sys_s": stats["sys_s"],
        "maxrss_kb": stats["maxrss_kb"],
        "exit_code": stats["exit_code"],
        "stdout": out,
        "stderr": err,
    }


def summarize(runs: list[dict]) -> dict:
    ok_runs = [r for r in runs if r["exit_code"] == 0]
    if not ok_runs:
        return {
            "runs": len(runs),
            "exit_code": runs[-1]["exit_code"],
            "wall_min_s": None,
            "wall_median_s": None,
            "cpu_min_s": None,
            "maxrss_kb": max(r["maxrss_kb"] for r in runs),
            "stderr_tail": runs[-1]["stderr"][-400:],
        }
    return {
        "runs": len(runs),
        "exit_code": 0,
        "wall_min_s": min(r["wall_s"] for r in ok_runs),
        "wall_median_s": statistics.median(r["wall_s"] for r in ok_runs),
        "cpu_min_s": min(r["cpu_s"] for r in ok_runs),
        "maxrss_kb": max(r["maxrss_kb"] for r in ok_runs),
        "stdout_tail": ok_runs[-1]["stdout"][-400:],
    }


def measure_repeated(cmd: list[str], repeats: int, cwd: Path | None = None, env: dict[str, str] | None = None) -> dict:
    runs = [run_measured(cmd, cwd=cwd, env=env) for _ in range(repeats)]
    summary = summarize(runs)
    summary["all_wall_s"] = [round(r["wall_s"], 4) for r in runs]
    summary["all_cpu_s"] = [round(r["cpu_s"], 4) for r in runs]
    return summary


def ensure_probe(env: dict[str, str]) -> Path:
    materialize(PROBE_PKG, PROBE_FILES)
    build = subprocess.run(
        ["moon", "build", PROBE_PKG, "--target", "native", "--release"],
        cwd=str(REPO_ROOT),
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    if build.returncode != 0:
        raise SystemExit(f"probe build failed:\n{build.stdout}\n{build.stderr}")
    exe = REPO_ROOT / "_build/native/release/build" / PROBE_PKG / f"{PROBE_PKG}.exe"
    if not exe.exists():
        raise SystemExit(f"probe binary not found at {exe}")
    return exe


def ensure_cli(env: dict[str, str]) -> Path:
    build = subprocess.run(
        ["moon", "build", "cmd/moon-warc", "--target", "native", "--release"],
        cwd=str(REPO_ROOT),
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    if build.returncode != 0:
        raise SystemExit(f"CLI build failed:\n{build.stdout}\n{build.stderr}")
    exe = REPO_ROOT / "_build/native/release/build/cmd/moon-warc/moon-warc.exe"
    if not exe.exists():
        raise SystemExit(f"CLI binary not found at {exe}")
    return exe


def warcio_cmd() -> list[str]:
    exe = shutil.which("warcio")
    if exe:
        return [exe]
    return [sys.executable, "-c", "from warcio.cli import main; main()"]


def fastwarc_script(mode: str) -> str:
    if mode == "scan":
        return (
            "import sys\n"
            "from fastwarc.warc import ArchiveIterator\n"
            "n = 0\n"
            "with open(sys.argv[1], 'rb') as f:\n"
            "    for rec in ArchiveIterator(f, parse_http=False):\n"
            "        n += 1\n"
            "        rec.reader.read()\n"
            "print('FASTWARC_RECORDS', n)\n"
        )
    if mode == "digest":
        return (
            "import sys\n"
            "from fastwarc.warc import ArchiveIterator\n"
            "n = 0\n"
            "with open(sys.argv[1], 'rb') as f:\n"
            "    for rec in ArchiveIterator(f, parse_http=False, verify_digests=True):\n"
            "        n += 1\n"
            "        rec.reader.read()\n"
            "print('FASTWARC_DIGEST_OK', n)\n"
        )
    if mode == "payload_digest":
        return (
            "import sys\n"
            "from fastwarc.warc import ArchiveIterator, has_valid_payload_digest\n"
            "n = 0\n"
            "with open(sys.argv[1], 'rb') as f:\n"
            "    for rec in ArchiveIterator(f, parse_http=True, func_filter=has_valid_payload_digest):\n"
            "        n += 1\n"
            "        rec.reader.read()\n"
            "print('FASTWARC_PAYLOAD_DIGEST_OK', n)\n"
        )
    if mode == "http":
        return (
            "import sys\n"
            "from fastwarc.warc import ArchiveIterator\n"
            "n = 0\n"
            "with open(sys.argv[1], 'rb') as f:\n"
            "    for rec in ArchiveIterator(f, parse_http=True):\n"
            "        n += 1\n"
            "        rec.reader.read()\n"
            "print('FASTWARC_HTTP_RECORDS', n)\n"
        )
    raise ValueError(mode)


def warcio_scan_script() -> str:
    return (
        "import sys\n"
        "from warcio.archiveiterator import ArchiveIterator\n"
        "n = 0\n"
        "with open(sys.argv[1], 'rb') as f:\n"
        "    for rec in ArchiveIterator(f):\n"
        "        n += 1\n"
        "        rec.content_stream().read()\n"
        "print('WARCIO_RECORDS', n)\n"
    )


def split_plain_warc(plain: bytes) -> list[bytes]:
    """Split a plain WARC/1.1 byte stream into per-record byte slices."""
    out = []
    pos = 0
    n = len(plain)
    while pos < n:
        hend = plain.find(b"\r\n\r\n", pos)
        if hend < 0:
            break
        hdr = plain[pos:hend]
        clen = 0
        for line in hdr.split(b"\r\n")[1:]:
            if line.lower().startswith(b"content-length:"):
                clen = int(line.split(b":", 1)[1].strip())
                break
        end = hend + 4 + clen + 4
        out.append(plain[pos:end])
        pos = end
    return out


def make_synthetic_corpus() -> bytes:
    """Reproduce the 240-record digest-bearing corpus from scripts/run_benchmarks.py."""
    body_txt = (
        "<!doctype html><html><body><h1>Benchmark Archive Record</h1>"
        "<p>ISO 28500 WARC & multi-member .warc.gz streaming throughput corpus for "
        "MoonBit across native, js, wasm, and wasm-gc targets.</p></body></html>\n"
    )
    raw_http = f"HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n\r\n{body_txt}".encode("utf-8")
    entity_dig = "sha256:" + base64.b32encode(hashlib.sha256(raw_http.split(b"\r\n\r\n", 1)[1]).digest()).decode("ascii")
    block_dig = "sha256:" + base64.b32encode(hashlib.sha256(raw_http).digest()).decode("ascii")
    parts = []
    for i in range(240):
        hdr = (
            "WARC/1.1\r\n"
            "WARC-Type: response\r\n"
            f"WARC-Record-ID: <urn:uuid:bench-{i}>\r\n"
            "WARC-Date: 2026-11-26T12:00:00Z\r\n"
            f"WARC-Target-URI: https://bench{i % 20}.example.org/page/{i}.html\r\n"
            "Content-Type: application/http; msgtype=response\r\n"
            f"Content-Length: {len(raw_http)}\r\n"
            f"WARC-Block-Digest: {block_dig}\r\n"
            f"WARC-Payload-Digest: {entity_dig}\r\n\r\n"
        ).encode("utf-8")
        parts.append(hdr + raw_http + b"\r\n\r\n")
    return b"".join(parts)


def parse_encode_lines(stdout: str) -> tuple[dict[int, int], dict[int, float]]:
    sizes: dict[int, int] = {}
    times: dict[int, float] = {}
    for line in stdout.splitlines():
        if line.startswith("ENCODE_GZ|"):
            kv = dict(item.split("=", 1) for item in line.split("|")[1:])
            level = int(kv["level"])
            sizes[level] = int(kv["gz_bytes"])
            times[level] = float(kv["us"])
    return sizes, times


def compression_report(probe: Path, env: dict[str, str], warc: Path, tmp: Path) -> dict:
    result: dict = {}
    syn_plain = make_synthetic_corpus()
    syn_path = tmp / "synthetic_240.warc"
    syn_path.write_bytes(syn_plain)
    enc = run_measured([str(probe), "encode", str(syn_path)], cwd=REPO_ROOT, env=env)
    syn_moon, syn_us = parse_encode_lines(enc["stdout"])
    syn_recs = split_plain_warc(syn_plain)
    syn_py = {level: sum(len(gzip.compress(r, compresslevel=level, mtime=0)) for r in syn_recs) for level in (1, 6, 9)}
    result["synthetic_240"] = {
        "plain_bytes": len(syn_plain),
        "records": len(syn_recs),
        "moon_warc_gz_bytes": syn_moon,
        "moon_warc_encode_us": syn_us,
        "cpython_gzip_bytes": syn_py,
    }

    real_plain_path = tmp / "real_subset_400.warc"
    ext = run_measured(
        [str(probe), "extract", str(warc), str(real_plain_path), "400"],
        cwd=REPO_ROOT,
        env=env,
    )
    if ext["exit_code"] != 0 or not real_plain_path.exists():
        result["real_subset"] = {"error": ext["stderr"][-400:]}
        return result
    real_plain = real_plain_path.read_bytes()
    enc = run_measured([str(probe), "encode", str(real_plain_path)], cwd=REPO_ROOT, env=env)
    real_moon, real_us = parse_encode_lines(enc["stdout"])
    real_recs = split_plain_warc(real_plain)
    real_py = {level: sum(len(gzip.compress(r, compresslevel=level, mtime=0)) for r in real_recs) for level in (1, 6, 9)}
    real_py_single = {level: len(gzip.compress(real_plain, compresslevel=level, mtime=0)) for level in (1, 6, 9)}
    result["real_subset"] = {
        "records": len(real_recs),
        "plain_bytes": len(real_plain),
        "moon_warc_gz_bytes": real_moon,
        "moon_warc_encode_us": real_us,
        "cpython_gzip_per_record_bytes": real_py,
        "cpython_gzip_single_member_bytes": real_py_single,
    }
    return result


def stage_report(probe: Path, env: dict[str, str], warc: Path, repeats: int) -> dict:
    stages: dict[str, list[float]] = {}
    meta: dict[str, str] = {}
    for _ in range(repeats):
        run = run_measured([str(probe), "stats", str(warc)], cwd=REPO_ROOT, env=env)
        if run["exit_code"] != 0:
            return {"error": run["stderr"][-400:]}
        for line in run["stdout"].splitlines():
            if line.startswith("STAGE|"):
                parts = line.split("|")
                name = parts[1]
                kv = dict(item.split("=", 1) for item in parts[2:])
                stages.setdefault(name, []).append(float(kv["us"]))
                meta[name + "_bytes"] = kv.get("bytes", "")
            elif "|" in line:
                k, v = line.split("|", 1)
                meta[k] = v
    return {
        "stages_us_min": {k: min(v) for k, v in stages.items()},
        "stages_us_all": stages,
        "meta": meta,
    }


def memory_scale_report(cli: Path, probe: Path, env: dict[str, str], warc: Path, tmp: Path, repeats: int) -> dict:
    x4 = tmp / "x4.warc.gz"
    data = warc.read_bytes()
    with open(x4, "wb") as f:
        for _ in range(4):
            f.write(data)
    out: dict = {"x4_bytes": x4.stat().st_size, "tools": {}}
    out["tools"]["moon_warc_inspect"] = measure_repeated(
        [str(cli), "inspect", str(x4), "--json"], repeats, cwd=REPO_ROOT, env=env
    )
    out["tools"]["moon_warc_validate"] = measure_repeated(
        [str(cli), "validate", str(x4), "--json"], repeats, cwd=REPO_ROOT, env=env
    )
    out["tools"]["moon_warc_index"] = measure_repeated(
        [str(cli), "index", str(x4), "-o", str(tmp / "x4.cdxj")], repeats, cwd=REPO_ROOT, env=env
    )
    out["tools"]["warcio_check"] = measure_repeated(warcio_cmd() + ["check", str(x4)], repeats, env=env)
    try:
        import fastwarc  # noqa: F401
        out["tools"]["fastwarc_scan"] = measure_repeated(
            [sys.executable, "-c", fastwarc_script("scan"), str(x4)], repeats, env=env
        )
    except Exception:
        pass
    return out


def print_summary(results: dict) -> None:
    print("\n=== Same real WARC: wall / CPU / peak RSS ===")
    print(f"{'tool':<24} {'wall_min_s':>10} {'cpu_min_s':>10} {'rss_mb':>8} {'rc':>3}")
    for name, r in results.get("tools", {}).items():
        wall = f"{r['wall_min_s']:.3f}" if r.get("wall_min_s") is not None else "FAIL"
        cpu = f"{r['cpu_min_s']:.3f}" if r.get("cpu_min_s") is not None else "FAIL"
        print(f"{name:<24} {wall:>10} {cpu:>10} {r['maxrss_kb']/1024:>8.1f} {r['exit_code']:>3}")
    if "memory_scale" in results:
        print("\n=== 4x concatenated WARC (126 MB): peak RSS scaling ===")
        print(f"{'tool':<24} {'wall_min_s':>10} {'rss_mb':>8} {'rc':>3}")
        for name, r in results["memory_scale"]["tools"].items():
            wall = f"{r['wall_min_s']:.3f}" if r.get("wall_min_s") is not None else "FAIL"
            print(f"{name:<24} {wall:>10} {r['maxrss_kb']/1024:>8.1f} {r['exit_code']:>3}")
    if "compression" in results:
        print("\n=== Compression ratio ===")
        for key in ("synthetic_240", "real_subset"):
            c = results["compression"].get(key)
            if not c or "error" in c:
                continue
            print(f"{key}: plain={c['plain_bytes']}B records={c['records']}")
            print(f"  moon-warc gz: {c['moon_warc_gz_bytes']}")
            py_key = "cpython_gzip_bytes" if "cpython_gzip_bytes" in c else "cpython_gzip_per_record_bytes"
            print(f"  cpython gzip: {c[py_key]}")
    if "stages" in results and "stages_us_min" in results["stages"]:
        print("\n=== MoonBit stage breakdown (min us) ===")
        for k, v in results["stages"]["stages_us_min"].items():
            print(f"  {k:<26} {v/1000:>10.2f} ms")
    if "microbench" in results:
        print("\n=== Per-package microbenchmarks ===")
        print(results["microbench"]["stdout"])


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--warc", required=True, help="path to a real .warc.gz file")
    ap.add_argument("--repeats", type=int, default=3, help="timed repeats per command (min reported)")
    ap.add_argument("--json-out", default="", help="write raw JSON results to this path")
    ap.add_argument("--skip-micro", action="store_true", help="skip moon bench per-package microbenchmarks")
    ap.add_argument("--skip-compression", action="store_true", help="skip compression ratio measurement")
    ap.add_argument("--skip-stages", action="store_true", help="skip MoonBit stage breakdown")
    ap.add_argument("--memory-scale", action="store_true", help="also measure 4x concatenated WARC peak RSS")
    args = ap.parse_args()

    warc = Path(args.warc).resolve()
    if not warc.exists():
        raise SystemExit(f"WARC not found: {warc}")
    env = moon_env()
    atexit.register(cleanup)
    cli = ensure_cli(env)
    probe = ensure_probe(env)
    tmp = Path(tempfile.mkdtemp(prefix="moon_warc_bench_"))
    results: dict = {
        "warc": str(warc),
        "warc_bytes": warc.stat().st_size,
        "warc_sha256": hashlib.sha256(warc.read_bytes()).hexdigest(),
        "repeats": args.repeats,
        "machine": {
            "platform": sys.platform,
            "python": sys.version.split()[0],
            "cpu_count": os.cpu_count(),
        },
    }
    try:
        tools: dict[str, dict] = {}
        tools["moon_warc_inspect"] = measure_repeated(
            [str(cli), "inspect", str(warc), "--json"], args.repeats, cwd=REPO_ROOT, env=env
        )
        tools["moon_warc_validate"] = measure_repeated(
            [str(cli), "validate", str(warc), "--json"], args.repeats, cwd=REPO_ROOT, env=env
        )
        tools["moon_warc_index"] = measure_repeated(
            [str(cli), "index", str(warc), "-o", str(tmp / "moon.cdxj")], args.repeats, cwd=REPO_ROOT, env=env
        )
        wc = warcio_cmd()
        tools["warcio_check"] = measure_repeated(wc + ["check", str(warc)], args.repeats, env=env)
        tools["warcio_index"] = measure_repeated(
            wc + ["index", str(warc), "-o", str(tmp / "warcio.cdxj")], args.repeats, env=env
        )
        tools["warcio_scan"] = measure_repeated(
            [sys.executable, "-c", warcio_scan_script(), str(warc)], args.repeats, env=env
        )
        try:
            import fastwarc  # noqa: F401
            have_fastwarc = True
        except Exception:
            have_fastwarc = False
        if have_fastwarc:
            tools["fastwarc_scan"] = measure_repeated(
                [sys.executable, "-c", fastwarc_script("scan"), str(warc)], args.repeats, env=env
            )
            tools["fastwarc_digest"] = measure_repeated(
                [sys.executable, "-c", fastwarc_script("digest"), str(warc)], args.repeats, env=env
            )
            tools["fastwarc_payload_digest"] = measure_repeated(
                [sys.executable, "-c", fastwarc_script("payload_digest"), str(warc)], args.repeats, env=env
            )
            tools["fastwarc_http"] = measure_repeated(
                [sys.executable, "-c", fastwarc_script("http"), str(warc)], args.repeats, env=env
            )
        results["tools"] = tools

        if args.memory_scale:
            results["memory_scale"] = memory_scale_report(cli, probe, env, warc, tmp, args.repeats)

        if not args.skip_compression:
            results["compression"] = compression_report(probe, env, warc, tmp)

        if not args.skip_stages:
            results["stages"] = stage_report(probe, env, warc, args.repeats)

        if not args.skip_micro:
            materialize(MICRO_PKG, MICRO_FILES)
            mb = run_measured(
                ["moon", "bench", "--release", "--target", "native", "-p", MICRO_PKG],
                cwd=REPO_ROOT,
                env=env,
            )
            results["microbench"] = {
                "exit_code": mb["exit_code"],
                "wall_s": mb["wall_s"],
                "stdout": mb["stdout"],
                "stderr": mb["stderr"][-1000:],
            }
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    if args.json_out:
        Path(args.json_out).write_text(json.dumps(results, indent=2), encoding="utf-8")

    print_summary(results)
    print("\nJSON:")
    print(json.dumps(results, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
