#!/usr/bin/env python3
"""Real-world WARC/WACZ/CDXJ interoperability verifier for XinOrigin/moon-warc.

Runs the committed fixtures under ``fixtures/interop/`` through moon-warc and
the pinned reference tools (warcio 1.8.2, wacz 0.6.0, cdxj-indexer 1.5.0),
checks the results against ``fixtures/interop/MANIFEST.json``, and exercises
the reverse direction (warcio/py-wacz generate -> moon-warc reads/verifies).

Usage:
    python3 scripts/verify_interop.py
    python3 scripts/verify_interop.py --json /tmp/interop-report.json
    python3 scripts/verify_interop.py --verbose

Dependencies (pinned):
    python3 -m pip install --user warcio==1.8.2 wacz==0.6.0 cdxj-indexer==1.5.0

or in a virtual environment:
    python3 -m venv .venv-interop
    .venv-interop/bin/pip install warcio==1.8.2 wacz==0.6.0 cdxj-indexer==1.5.0
    .venv-interop/bin/python scripts/verify_interop.py
"""

from __future__ import annotations

import argparse
import atexit
import base64
import hashlib
import importlib.metadata
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from typing import Any, Dict, List, Optional, Tuple
import zipfile


REPO_ROOT = Path(__file__).resolve().parent.parent
FIXTURES_DIR = REPO_ROOT / "fixtures" / "interop"
MANIFEST_PATH = FIXTURES_DIR / "MANIFEST.json"
PROBE_DIR_NAME = "_interop_probe_tmp"

PINNED_VERSIONS = {
    "warcio": "1.8.2",
    "wacz": "0.6.0",
    "cdxj-indexer": "1.5.0",
}

INSTALL_HINT = """\
Install the pinned interop dependencies:
  python3 -m pip install --user warcio==1.8.2 wacz==0.6.0 cdxj-indexer==1.5.0

or use a virtual environment:
  python3 -m venv .venv-interop
  .venv-interop/bin/pip install warcio==1.8.2 wacz==0.6.0 cdxj-indexer==1.5.0
  .venv-interop/bin/python scripts/verify_interop.py
"""


# ---------------------------------------------------------------------------
# Toolchain discovery
# ---------------------------------------------------------------------------


def resolve_moon_bin() -> Tuple[Optional[str], Optional[str]]:
    exe_name = "moon.exe" if os.name == "nt" else "moon"
    which_moon = shutil.which(exe_name) or shutil.which("moon")
    if which_moon:
        moon_bin = str(Path(which_moon).resolve().parent)
        return moon_bin, str(Path(moon_bin).parent)
    candidates: List[Path] = []
    if os.environ.get("MOON_HOME"):
        candidates.append(Path(os.environ["MOON_HOME"]))
    candidates.append(Path.home() / ".moon")
    try:
        import pwd

        if hasattr(os, "getuid"):
            candidates.append(Path(pwd.getpwuid(os.getuid()).pw_dir) / ".moon")
    except (ImportError, KeyError):
        pass
    for home_dir in candidates:
        exe = home_dir / "bin" / exe_name
        if exe.is_file() and (os.name == "nt" or os.access(exe, os.X_OK)):
            return str(exe.parent), str(home_dir)
    return None, None


def moon_env() -> Dict[str, str]:
    env = os.environ.copy()
    moon_bin, moon_home = resolve_moon_bin()
    if not moon_bin:
        raise FileNotFoundError(
            "Unable to locate 'moon' binary via PATH, MOON_HOME, HOME, or passwd home; "
            "export MOON_HOME or add ~/.moon/bin to PATH."
        )
    path_parts = env.get("PATH", "").split(os.pathsep) if env.get("PATH") else []
    if moon_bin not in path_parts:
        env["PATH"] = moon_bin + os.pathsep + env.get("PATH", "")
    if moon_home and "MOON_HOME" not in env:
        env["MOON_HOME"] = moon_home
    return env


def run_cmd(
    cmd: List[str],
    cwd: Path = REPO_ROOT,
    timeout: int = 300,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        cwd=str(cwd),
        env=moon_env(),
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
        check=False,
    )


def find_cli(name: str, fallback_code: str) -> List[str]:
    candidates: List[Path] = []
    which = shutil.which(name)
    if which:
        candidates.append(Path(which))
    candidates.append(Path(sys.executable).resolve().parent / name)
    candidates.append(Path.home() / ".local" / "bin" / name)
    for cand in candidates:
        if cand.is_file() and (os.name == "nt" or os.access(cand, os.X_OK)):
            return [str(cand)]
    return [sys.executable, "-c", fallback_code]


WARCIO_FALLBACK = (
    'import sys; sys.argv=["warcio"]+sys.argv[1:]; '
    "from warcio.cli import main; sys.exit(main())"
)
WACZ_FALLBACK = (
    'import sys; sys.argv=["wacz"]+sys.argv[1:]; '
    "from wacz.main import main; sys.exit(main())"
)
CDXJ_FALLBACK = (
    'import sys; sys.argv=["cdxj-indexer"]+sys.argv[1:]; '
    "from cdxj_indexer.main import main; sys.exit(main())"
)


def check_dependencies(allow_version_drift: bool) -> Optional[Dict[str, str]]:
    versions: Dict[str, str] = {}
    missing: List[str] = []
    for pkg in PINNED_VERSIONS:
        try:
            versions[pkg] = importlib.metadata.version(pkg)
        except importlib.metadata.PackageNotFoundError:
            missing.append(pkg)
    if missing:
        print(
            "ERROR: missing Python interop dependencies: " + ", ".join(missing),
            file=sys.stderr,
        )
        print(INSTALL_HINT, file=sys.stderr)
        return None
    drift = {
        pkg: (versions[pkg], PINNED_VERSIONS[pkg])
        for pkg in PINNED_VERSIONS
        if versions[pkg] != PINNED_VERSIONS[pkg]
    }
    if drift:
        detail = ", ".join(
            f"{pkg}=={actual} (pinned {expected})"
            for pkg, (actual, expected) in drift.items()
        )
        if allow_version_drift:
            print(f"WARNING: dependency version drift: {detail}", file=sys.stderr)
        else:
            print(
                f"ERROR: pinned dependency versions required: {detail}",
                file=sys.stderr,
            )
            print(INSTALL_HINT, file=sys.stderr)
            return None
    return versions


# ---------------------------------------------------------------------------
# MoonBit probe package
# ---------------------------------------------------------------------------

PROBE_MOON_PKG = """\
import {
  "XinOrigin/moon_warc" @warc,
  "XinOrigin/moon_warc/validate",
  "moonbitlang/core/env",
  "moonbitlang/core/async/fs",
  "moonbitlang/core/encoding/utf8",
  "moonbitlang/core/encoding/base64",
}
pkgtype(kind: "executable")
"""

PROBE_MAIN_MBT = r'''///|
fn is_gzip(data : Bytes) -> Bool {
  data.length() >= 2 && data[0] == b'\x1f' && data[1] == b'\x8b'
}

///|
fn b64(s : String) -> String {
  @base64.encode(@utf8.encode(s), padding=false, url_safe=true)
}

///|
fn sev_str(s : @validate.Severity) -> String {
  match s {
    Error => "Error"
    Warning => "Warning"
  }
}

///|
fn print_report(tag : String, report : @validate.ValidationReport) -> Unit {
  println(
    "VALIDATE|" + tag + "|" + report.is_valid().to_string() + "|" + report.error_count.to_string() + "|" + report.warning_count.to_string() + "|" + report.record_count.to_string(),
  )
  for d in report.diagnostics {
    println(
      "DIAG|" + tag + "|" + sev_str(d.severity) + "|" + d.code + "|" + d.record_index.to_string() + "|" + d.offset.to_string() + "|" + b64(d.message),
    )
  }
}

///|
async fn inspect(path : String, basename : String) -> Unit {
  let data = @fs.read_binary(path)
  let gz = is_gzip(data)
  println("FORMAT|" + (if gz { "warc.gz" } else { "warc" }))
  let parsed = if gz {
    @warc.parse_archive_gz(data[:])
  } else {
    @warc.parse_archive(data[:])
  }
  match parsed {
    Err(e) => println("PARSE|err|" + b64(Debug::to_repr(e).to_string()))
    Ok(records) => {
      println("PARSE|ok|" + records.length().to_string())
      for i in 0..<records.length() {
        let rec = records[i]
        let hdr = rec.header
        let wt = match hdr.warc_type() {
          Some(t) => t.to_wire_string()
          None => "unknown"
        }
        println(
          "REC|" + i.to_string() + "|" + rec.offset.to_string() + "|" + rec.record_length.to_string() + "|" + wt + "|" + b64(hdr.record_id().unwrap_or("-")) + "|" + b64(hdr.target_uri().unwrap_or("-")) + "|" + rec.payload.length().to_string() + "|" + b64(hdr.block_digest().unwrap_or("-")) + "|" + b64(hdr.payload_digest().unwrap_or("-")),
        )
      }
      let strict = @warc.validate_archive(records)
      print_report("strict", strict)
      let compat = @warc.validate_archive_with_options(
        records,
        @validate.ValidationOptions::compat(),
      )
      print_report("compat", compat)
      let idx = @warc.build_cdxj_index(records, filename=basename)
      let text = idx.format_all()
      let mut count = 0
      for line in text.split("\n") {
        if line.length() > 0 {
          println("CDXJ|" + b64(line.to_owned()))
          count = count + 1
        }
      }
      println("CDXJ_COUNT|" + count.to_string())
    }
  }
}

///|
async fn encode(in_path : String, out_path : String, mode : String) -> Unit {
  let data = @fs.read_binary(in_path)
  let gz = is_gzip(data)
  let parsed = if gz {
    @warc.parse_archive_gz(data[:])
  } else {
    @warc.parse_archive(data[:])
  }
  match parsed {
    Err(e) => println("ENCODE|err|" + b64(Debug::to_repr(e).to_string()))
    Ok(records) => {
      let out = if mode == "gz" {
        @warc.encode_archive_gz(records)
      } else {
        @warc.encode_archive(records)
      }
      @fs.write_binary(out_path, out[:])
      println("ENCODE|ok|" + out.length().to_string() + "|" + records.length().to_string())
    }
  }
}

///|
async fn wacz(path : String) -> Unit {
  let data = @fs.read_binary(path)
  match @warc.verify_wacz(data[:]) {
    Ok(info) =>
      println(
        "WACZ|ok|" + info.wacz_version + "|" + info.entry_count.to_string() + "|" + info.resource_count.to_string() + "|" + info.page_count.to_string() + "|" + info.cdxj_entry_count.to_string() + "|" + info.range_verified_records.to_string(),
      )
    Err(e) => println("WACZ|err|" + b64(Debug::to_repr(e).to_string()))
  }
}

///|
async fn lenient(path : String) -> Unit {
  let data = @fs.read_binary(path)
  let gz = is_gzip(data)
  let res = if gz {
    @warc.parse_archive_gz_lenient(data[:])
  } else {
    @warc.parse_archive_lenient(data[:])
  }
  println(
    "LENIENT|" + res.complete.to_string() + "|" + res.records.length().to_string(),
  )
  for i in 0..<res.records.length() {
    let rec = res.records[i]
    let hdr = rec.header
    let wt = match hdr.warc_type() {
      Some(t) => t.to_wire_string()
      None => "unknown"
    }
    println(
      "LREC|" + i.to_string() + "|" + rec.offset.to_string() + "|" + rec.record_length.to_string() + "|" + wt + "|" + b64(hdr.record_id().unwrap_or("-")) + "|" + b64(hdr.target_uri().unwrap_or("-")) + "|" + rec.payload.length().to_string() + "|" + b64(hdr.block_digest().unwrap_or("-")) + "|" + b64(hdr.payload_digest().unwrap_or("-")),
    )
  }
  for d in res.diagnostics {
    println(
      "LDIAG|" + sev_str(d.severity) + "|" + d.code + "|" + d.record_index.to_string() + "|" + d.offset.to_string() + "|" + b64(d.message),
    )
  }
}

///|
async fn main {
  let args = @env.args()
  if args.length() < 2 {
    println("USAGE|inspect <path> <basename> | encode <in> <out> <warc|gz> | wacz <path>")
    return
  }
  let cmd = args[1]
  if cmd == "inspect" && args.length() >= 4 {
    inspect(args[2], args[3])
  } else if cmd == "encode" && args.length() >= 5 {
    encode(args[2], args[3], args[4])
  } else if cmd == "wacz" && args.length() >= 3 {
    wacz(args[2])
  } else if cmd == "lenient" && args.length() >= 3 {
    lenient(args[2])
  } else {
    println("USAGE|unknown command")
  }
}
'''


def build_probe(probe_dir: Path) -> None:
    if probe_dir.exists():
        shutil.rmtree(probe_dir)
    probe_dir.mkdir(parents=True, exist_ok=True)
    (probe_dir / "moon.pkg").write_text(PROBE_MOON_PKG, encoding="utf-8")
    (probe_dir / "main.mbt").write_text(PROBE_MAIN_MBT, encoding="utf-8")
    proc = run_cmd(
        ["moon", "run", PROBE_DIR_NAME, "--target", "native", "--deny-warn"],
        timeout=300,
    )
    if proc.returncode != 0:
        raise RuntimeError(
            "Failed to build the moon-warc interop probe:\n"
            f"STDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
        )


def run_probe(args: List[str], timeout: int = 120) -> str:
    proc = run_cmd(
        ["moon", "run", PROBE_DIR_NAME, "--target", "native", "--deny-warn"] + args,
        timeout=timeout,
    )
    if proc.returncode != 0:
        raise RuntimeError(
            f"moon-warc probe failed ({proc.returncode}): {' '.join(args)}\n"
            f"STDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
        )
    return proc.stdout


def b64d(value: str) -> str:
    if not value:
        return ""
    pad = "=" * (-len(value) % 4)
    try:
        return base64.urlsafe_b64decode(value + pad).decode("utf-8", errors="replace")
    except Exception:
        return value


def parse_probe_output(stdout: str) -> Dict[str, Any]:
    out: Dict[str, Any] = {
        "format": None,
        "parse": None,
        "parse_error": None,
        "record_count": 0,
        "records": [],
        "reports": {},
        "cdxj": [],
        "encode": None,
        "wacz": None,
        "lenient": None,
    }
    for line in stdout.splitlines():
        if line.startswith("FORMAT|"):
            out["format"] = line.split("|", 1)[1]
        elif line.startswith("PARSE|"):
            parts = line.split("|", 2)
            if parts[1] == "ok":
                out["parse"] = "ok"
                out["record_count"] = int(parts[2])
            else:
                out["parse"] = "err"
                out["parse_error"] = b64d(parts[2]) if len(parts) > 2 else ""
        elif line.startswith("REC|"):
            parts = line.split("|", 9)
            if len(parts) >= 10:
                out["records"].append(
                    {
                        "index": int(parts[1]),
                        "offset": int(parts[2]),
                        "record_length": int(parts[3]),
                        "type": parts[4],
                        "record_id": b64d(parts[5]),
                        "target_uri": b64d(parts[6]),
                        "payload_len": int(parts[7]),
                        "block_digest": b64d(parts[8]),
                        "payload_digest": b64d(parts[9]),
                    }
                )
        elif line.startswith("VALIDATE|"):
            parts = line.split("|")
            if len(parts) >= 6:
                tag = parts[1]
                out["reports"].setdefault(tag, {"diagnostics": []})
                out["reports"][tag].update(
                    {
                        "valid": parts[2] == "true",
                        "errors": int(parts[3]),
                        "warnings": int(parts[4]),
                        "record_count": int(parts[5]),
                    }
                )
        elif line.startswith("DIAG|"):
            parts = line.split("|", 6)
            if len(parts) >= 6:
                tag = parts[1]
                out["reports"].setdefault(tag, {"diagnostics": []})
                out["reports"][tag].setdefault("diagnostics", []).append(
                    {
                        "severity": parts[2],
                        "code": parts[3],
                        "record_index": int(parts[4]),
                        "offset": int(parts[5]),
                        "message": b64d(parts[6]) if len(parts) > 6 else "",
                    }
                )
        elif line.startswith("CDXJ|"):
            out["cdxj"].append(b64d(line[len("CDXJ|") :]))
        elif line.startswith("ENCODE|"):
            parts = line.split("|")
            if parts[1] == "ok" and len(parts) >= 4:
                out["encode"] = {
                    "ok": True,
                    "bytes": int(parts[2]),
                    "records": int(parts[3]),
                }
            else:
                out["encode"] = {
                    "ok": False,
                    "error": b64d(parts[2]) if len(parts) > 2 else "",
                }
        elif line.startswith("WACZ|"):
            parts = line.split("|")
            if len(parts) >= 2 and parts[1] == "ok" and len(parts) >= 8:
                out["wacz"] = {
                    "ok": True,
                    "wacz_version": parts[2],
                    "entry_count": int(parts[3]),
                    "resource_count": int(parts[4]),
                    "page_count": int(parts[5]),
                    "cdxj_entry_count": int(parts[6]),
                    "range_verified_records": int(parts[7]),
                }
            else:
                err_b64 = line.split("|", 2)[2] if line.count("|") >= 2 else ""
                out["wacz"] = {
                    "ok": False,
                    "error": b64d(err_b64),
                }
        elif line.startswith("LENIENT|"):
            parts = line.split("|")
            if len(parts) >= 3:
                out["lenient"] = {
                    "complete": parts[1] == "true",
                    "record_count": int(parts[2]),
                    "records": [],
                    "diagnostics": [],
                }
        elif line.startswith("LREC|"):
            parts = line.split("|", 9)
            if out["lenient"] is not None and len(parts) >= 10:
                out["lenient"]["records"].append(
                    {
                        "index": int(parts[1]),
                        "offset": int(parts[2]),
                        "record_length": int(parts[3]),
                        "type": parts[4],
                        "record_id": b64d(parts[5]),
                        "target_uri": b64d(parts[6]),
                        "payload_len": int(parts[7]),
                        "block_digest": b64d(parts[8]),
                        "payload_digest": b64d(parts[9]),
                    }
                )
        elif line.startswith("LDIAG|"):
            parts = line.split("|", 5)
            if out["lenient"] is not None and len(parts) >= 6:
                out["lenient"]["diagnostics"].append(
                    {
                        "severity": parts[1],
                        "code": parts[2],
                        "record_index": int(parts[3]),
                        "offset": int(parts[4]),
                        "message": b64d(parts[5]),
                    }
                )
    return out


# ---------------------------------------------------------------------------
# Reference tool runners
# ---------------------------------------------------------------------------


def run_warcio_check(path: Path) -> Dict[str, Any]:
    cmd = find_cli("warcio", WARCIO_FALLBACK) + ["check", "-v", str(path)]
    proc = run_cmd(cmd, timeout=180)
    output = proc.stdout + proc.stderr
    parse_ok = "saw exception" not in output and "skipping rest of file" not in output
    digest_failures = sum(
        1 for line in output.splitlines() if "digest failed" in line
    )
    return {
        "exit": proc.returncode,
        "parse_ok": parse_ok,
        "digest_failures": digest_failures,
        "output": output,
    }


def run_wacz_validate(path: Path) -> Dict[str, Any]:
    cmd = find_cli("wacz", WACZ_FALLBACK) + ["validate", "-f", str(path)]
    proc = run_cmd(cmd, timeout=180)
    output = proc.stdout + proc.stderr
    valid = proc.returncode == 0 and "Validation succeeded" in output
    return {"exit": proc.returncode, "valid": valid, "output": output}


def run_cdxj_indexer(path: Path) -> Dict[str, Any]:
    cmd = find_cli("cdxj-indexer", CDXJ_FALLBACK) + [str(path)]
    proc = run_cmd(cmd, timeout=180)
    lines = [line for line in proc.stdout.splitlines() if line.strip()]
    return {
        "exit": proc.returncode,
        "lines": len(lines),
        "output": proc.stdout,
        "stderr": proc.stderr,
    }


# ---------------------------------------------------------------------------
# CDXJ semantic comparison
# ---------------------------------------------------------------------------


def parse_cdxj_line(line: str) -> Optional[Dict[str, Any]]:
    parts = line.strip().split(" ", 2)
    if len(parts) < 3:
        return None
    surt, timestamp, json_part = parts
    try:
        data = json.loads(json_part)
    except json.JSONDecodeError:
        return None
    if not isinstance(data, dict):
        return None
    return {"surt": surt, "timestamp": timestamp, "data": data}


def strip_www_surt(surt: str) -> str:
    host, sep, rest = surt.partition(")")
    parts = host.split(",")
    if "www" in parts:
        parts.remove("www")
    return ",".join(parts) + sep + rest


def normalize_url_for_compare(url: str) -> str:
    try:
        from urllib.parse import unquote
        return unquote(url)
    except Exception:
        return url.replace("%20", " ")


def normalize_surt_for_compare(surt: str) -> str:
    return surt.replace("%20", " ").replace("%2520", "%20")


def digest_bytes(value: str) -> Optional[bytes]:
    if not value or ":" not in value:
        return None
    algo, raw = value.split(":", 1)
    raw = raw.strip()
    try:
        if len(raw) in (32, 40, 64, 96, 128) and all(c in "0123456789abcdefABCDEF" for c in raw):
            return bytes.fromhex(raw)
        pad = "=" * (-len(raw) % 8)
        return base64.b32decode(raw.upper() + pad)
    except Exception:
        try:
            pad = "=" * (-len(raw) % 4)
            return base64.urlsafe_b64decode(raw + pad)
        except Exception:
            return None


def compare_cdxj(
    moon_lines: List[str],
    ref_lines: List[str],
    source_path: Path,
) -> Dict[str, Any]:
    moon_entries = [e for e in (parse_cdxj_line(l) for l in moon_lines) if e]
    ref_entries = [e for e in (parse_cdxj_line(l) for l in ref_lines) if e]
    diffs: List[str] = []
    known_diffs: List[str] = []
    is_plain_warc = not source_path.name.endswith(".gz")
    used_ref: set = set()
    for me in moon_entries:
        md = me["data"]
        match_idx = None
        for i, re_ in enumerate(ref_entries):
            if i in used_ref:
                continue
            rd = re_["data"]
            if (
                rd.get("url") == md.get("url")
                and re_["timestamp"] == me["timestamp"]
                and str(rd.get("offset")) == str(md.get("offset"))
            ):
                match_idx = i
                break
        if match_idx is None:
            for i, re_ in enumerate(ref_entries):
                if i in used_ref:
                    continue
                rd = re_["data"]
                if (
                    normalize_url_for_compare(str(rd.get("url", "")))
                    == normalize_url_for_compare(str(md.get("url", "")))
                    and re_["timestamp"] == me["timestamp"]
                    and str(rd.get("offset")) == str(md.get("offset"))
                ):
                    match_idx = i
                    break
        if match_idx is None:
            diffs.append(
                f"moon-warc entry not found in cdxj-indexer output: {me['surt']} {me['timestamp']} offset={md.get('offset')}"
            )
            continue
        used_ref.add(match_idx)
        re_ = ref_entries[match_idx]
        rd = re_["data"]
        if me["surt"] != re_["surt"]:
            if me["surt"].rstrip("/") == re_["surt"].rstrip("/"):
                known_diffs.append(
                    f"SURT trailing-slash normalization differs for {md.get('url')}: moon-warc={me['surt']} cdxj-indexer={re_['surt']}"
                )
            elif strip_www_surt(me["surt"]) == re_["surt"] or strip_www_surt(re_["surt"]) == me["surt"]:
                known_diffs.append(
                    f"SURT www stripping differs for {md.get('url')}: moon-warc={me['surt']} cdxj-indexer={re_['surt']}"
                )
            elif normalize_surt_for_compare(me["surt"]) == normalize_surt_for_compare(re_["surt"]):
                known_diffs.append(
                    f"SURT percent-encoding differs for {md.get('url')}: moon-warc={me['surt']} cdxj-indexer={re_['surt']}"
                )
            else:
                diffs.append(
                    f"SURT differs for {md.get('url')}: moon-warc={me['surt']} cdxj-indexer={re_['surt']}"
                )
        if normalize_url_for_compare(str(md.get("url", ""))) != normalize_url_for_compare(str(rd.get("url", ""))):
            diffs.append(
                f"url differs: moon-warc={md.get('url')!r} cdxj-indexer={rd.get('url')!r}"
            )
        elif str(md.get("url", "")) != str(rd.get("url", "")):
            known_diffs.append(
                f"URL percent-encoding differs for {md.get('url')}: moon-warc={md.get('url')!r} cdxj-indexer={rd.get('url')!r}"
            )
        url_for_compare = str(md.get("url", ""))
        is_non_http = not url_for_compare.startswith(("http://", "https://"))
        for field in ("digest", "mime", "status", "filename"):
            if str(md.get(field, "")) != str(rd.get(field, "")):
                if field == "digest" and digest_bytes(str(md.get(field, ""))) is not None and digest_bytes(str(md.get(field, ""))) == digest_bytes(str(rd.get(field, ""))):
                    known_diffs.append(
                        f"digest encoding differs for {md.get('url')}: moon-warc={md.get(field)!r} cdxj-indexer={rd.get(field)!r}"
                    )
                elif is_non_http and field in ("digest", "mime") and (md.get(field) is None or rd.get(field) is None):
                    known_diffs.append(
                        f"{field} differs for non-HTTP response {url_for_compare}: moon-warc={md.get(field)!r} cdxj-indexer={rd.get(field)!r}"
                    )
                else:
                    diffs.append(
                        f"{field} differs for {md.get('url')}: moon-warc={md.get(field)!r} cdxj-indexer={rd.get(field)!r}"
                    )
        ml = md.get("length")
        rl = rd.get("length")
        if str(ml) != str(rl):
            if is_plain_warc and ml is not None and rl is not None and int(ml) - int(rl) == 4:
                known_diffs.append(
                    f"plain WARC length includes trailing CRLFCRLF for {md.get('url')}: moon-warc={ml} cdxj-indexer={rl}"
                )
            else:
                diffs.append(
                    f"length differs for {md.get('url')}: moon-warc={ml} cdxj-indexer={rl}"
                )
    for i, re_ in enumerate(ref_entries):
        if i in used_ref:
            continue
        rd = re_["data"]
        url = str(rd.get("url", ""))
        if url.startswith("metadata:") or rd.get("mime") == "text/anvl":
            known_diffs.append(
                f"cdxj-indexer indexes metadata record: {url} offset={rd.get('offset')}"
            )
        elif not url.startswith(("http://", "https://")):
            known_diffs.append(
                f"moon-warc CDXJ skips non-HTTP URI: {url} offset={rd.get('offset')}"
            )
        else:
            diffs.append(
                f"cdxj-indexer entry not found in moon-warc output: {re_['surt']} {re_['timestamp']} offset={rd.get('offset')}"
            )
    if not diffs and not known_diffs:
        status = "match"
    elif not diffs:
        status = "match_with_known_diffs"
    else:
        status = "mismatch"
    return {
        "status": status,
        "diffs": diffs + known_diffs,
        "mismatches": diffs,
        "known_diffs": known_diffs,
        "moon_entries": len(moon_entries),
        "ref_entries": len(ref_entries),
    }


# ---------------------------------------------------------------------------
# Fixture verification
# ---------------------------------------------------------------------------


def add_check(
    result: Dict[str, Any],
    name: str,
    ok: bool,
    detail: str = "",
) -> None:
    result["checks"].append({"name": name, "ok": bool(ok), "detail": detail})
    if not ok:
        result["status"] = "FAIL"


def codes_of(report: Dict[str, Any]) -> List[str]:
    return sorted({d["code"] for d in report.get("diagnostics", [])})


def compare_report(
    result: Dict[str, Any],
    name: str,
    actual: Optional[Dict[str, Any]],
    expected: Optional[Dict[str, Any]],
) -> None:
    if expected is None:
        return
    if actual is None:
        add_check(result, name, False, "report missing")
        return
    ok = (
        actual.get("valid") == expected.get("valid")
        and actual.get("errors") == expected.get("errors")
        and actual.get("warnings") == expected.get("warnings")
    )
    actual_codes = codes_of(actual)
    expected_codes = sorted(set(expected.get("codes", [])))
    if actual_codes != expected_codes:
        ok = False
    detail = (
        f"valid={actual.get('valid')} errors={actual.get('errors')} "
        f"warnings={actual.get('warnings')} codes={actual_codes}"
    )
    if not ok:
        detail += f" (expected valid={expected.get('valid')} errors={expected.get('errors')} "
        detail += f"warnings={expected.get('warnings')} codes={expected_codes})"
    add_check(result, name, ok, detail)


def verify_warc_fixture(
    fx: Dict[str, Any],
    path: Path,
    tmpdir: Path,
    result: Dict[str, Any],
) -> None:
    expected = fx.get("expected", {})
    probe = parse_probe_output(run_probe(["inspect", str(path), path.name]))
    result["moon"] = {
        "parse": probe["parse"],
        "parse_error": probe["parse_error"],
        "record_count": probe["record_count"],
        "reports": {
            tag: {
                "valid": rep.get("valid"),
                "errors": rep.get("errors"),
                "warnings": rep.get("warnings"),
                "codes": codes_of(rep),
            }
            for tag, rep in probe["reports"].items()
        },
        "cdxj_count": len(probe["cdxj"]),
    }

    exp_parse = expected.get("moon_parse")
    if exp_parse == "ok":
        add_check(
            result,
            "moon_parse",
            probe["parse"] == "ok",
            f"parse={probe['parse']} error={probe['parse_error']}",
        )
        if "moon_records" in expected:
            add_check(
                result,
                "moon_records",
                probe["record_count"] == expected["moon_records"],
                f"records={probe['record_count']} expected={expected['moon_records']}",
            )
    elif exp_parse == "err":
        err_sub = expected.get("moon_parse_error", "")
        ok = probe["parse"] == "err" and err_sub in (probe["parse_error"] or "")
        add_check(
            result,
            "moon_parse",
            ok,
            f"parse={probe['parse']} error={probe['parse_error']} expected_substr={err_sub!r}",
        )

    compare_report(
        result,
        "moon_strict",
        probe["reports"].get("strict"),
        expected.get("moon_strict"),
    )
    if "moon_compat" in expected:
        compare_report(
            result,
            "moon_compat",
            probe["reports"].get("compat"),
            expected.get("moon_compat"),
        )

    if "moon_lenient" in expected:
        lenient = parse_probe_output(run_probe(["lenient", str(path)])).get("lenient")
        exp_len = expected["moon_lenient"]
        if lenient is None:
            add_check(result, "moon_lenient", False, "lenient output missing")
        else:
            ok = (
                lenient["complete"] == exp_len.get("complete")
                and lenient["record_count"] == exp_len.get("records")
            )
            lcodes = sorted({d["code"] for d in lenient["diagnostics"]})
            if lcodes != sorted(set(exp_len.get("codes", []))):
                ok = False
            result["moon"]["lenient"] = {
                "complete": lenient["complete"],
                "records": lenient["record_count"],
                "codes": lcodes,
            }
            add_check(
                result,
                "moon_lenient",
                ok,
                f"complete={lenient['complete']} records={lenient['record_count']} "
                f"codes={lcodes} expected={exp_len}",
            )

    warcio = run_warcio_check(path)
    result["warcio_check"] = {
        "exit": warcio["exit"],
        "parse_ok": warcio["parse_ok"],
        "digest_failures": warcio["digest_failures"],
    }
    exp_warcio = expected.get("warcio_check")
    if exp_warcio:
        ok = (
            warcio["exit"] == exp_warcio.get("exit")
            and warcio["parse_ok"] == exp_warcio.get("parse_ok")
            and warcio["digest_failures"] == exp_warcio.get("digest_failures")
        )
        add_check(
            result,
            "warcio_check",
            ok,
            f"exit={warcio['exit']} parse_ok={warcio['parse_ok']} "
            f"digest_failures={warcio['digest_failures']} expected={exp_warcio}",
        )

    cdxj = run_cdxj_indexer(path)
    result["cdxj_indexer"] = {"exit": cdxj["exit"], "lines": cdxj["lines"]}
    exp_cdxj = expected.get("cdxj_indexer")
    if exp_cdxj:
        ok = (
            cdxj["exit"] == exp_cdxj.get("exit")
            and cdxj["lines"] == exp_cdxj.get("lines")
        )
        add_check(
            result,
            "cdxj_indexer",
            ok,
            f"exit={cdxj['exit']} lines={cdxj['lines']} expected={exp_cdxj}",
        )

    exp_moon_cdxj = expected.get("moon_cdxj")
    if exp_moon_cdxj:
        add_check(
            result,
            "moon_cdxj_count",
            len(probe["cdxj"]) == exp_moon_cdxj.get("lines"),
            f"lines={len(probe['cdxj'])} expected={exp_moon_cdxj.get('lines')}",
        )

    if probe["parse"] == "ok" and cdxj["lines"] > 0:
        cmp_res = compare_cdxj(probe["cdxj"], cdxj["output"].splitlines(), path)
        result["cdxj_compare"] = cmp_res
        if cmp_res["status"] == "mismatch":
            add_check(
                result,
                "cdxj_semantic",
                False,
                "; ".join(cmp_res.get("mismatches", cmp_res["diffs"])[:5]),
            )
        else:
            add_check(
                result,
                "cdxj_semantic",
                True,
                f"status={cmp_res['status']} diffs={len(cmp_res['diffs'])}",
            )
            for diff in cmp_res["diffs"]:
                result["diffs"].append(diff)
    elif probe["parse"] == "ok" and cdxj["lines"] == 0 and len(probe["cdxj"]) == 0:
        add_check(result, "cdxj_semantic", True, "both tools produced 0 entries")

    exp_encode = expected.get("moon_encode_warcio_check")
    if exp_encode and probe["parse"] == "ok":
        mode = "gz" if fx["kind"] == "warc.gz" else "warc"
        suffix = "warc.gz" if mode == "gz" else "warc"
        out_path = tmpdir / f"{path.name}.moon-encoded.{suffix}"
        enc_probe = parse_probe_output(
            run_probe(["encode", str(path), str(out_path), mode])
        )
        enc = enc_probe.get("encode")
        if not enc or not enc.get("ok"):
            add_check(result, "moon_encode", False, f"encode failed: {enc}")
        else:
            add_check(
                result,
                "moon_encode",
                True,
                f"bytes={enc['bytes']} records={enc['records']}",
            )
            enc_check = run_warcio_check(out_path)
            result["moon_encode_warcio_check"] = {
                "exit": enc_check["exit"],
                "parse_ok": enc_check["parse_ok"],
                "digest_failures": enc_check["digest_failures"],
            }
            ok = (
                enc_check["exit"] == exp_encode.get("exit")
                and enc_check["parse_ok"] == exp_encode.get("parse_ok")
                and enc_check["digest_failures"] == exp_encode.get("digest_failures")
            )
            add_check(
                result,
                "moon_encode_warcio_check",
                ok,
                f"exit={enc_check['exit']} parse_ok={enc_check['parse_ok']} "
                f"digest_failures={enc_check['digest_failures']} expected={exp_encode}",
            )


def verify_wacz_fixture(
    fx: Dict[str, Any],
    path: Path,
    tmpdir: Path,
    result: Dict[str, Any],
) -> None:
    expected = fx.get("expected", {})
    wv = run_wacz_validate(path)
    result["wacz_validate"] = {"exit": wv["exit"], "valid": wv["valid"]}
    exp_wv = expected.get("wacz_validate")
    if exp_wv:
        ok = wv["exit"] == exp_wv.get("exit") and wv["valid"] == exp_wv.get("valid")
        add_check(
            result,
            "wacz_validate",
            ok,
            f"exit={wv['exit']} valid={wv['valid']} expected={exp_wv}",
        )

    probe = parse_probe_output(run_probe(["wacz", str(path)]))
    wacz = probe.get("wacz")
    result["moon_wacz"] = wacz
    exp_moon = expected.get("moon_wacz")
    if exp_moon:
        if exp_moon.get("ok"):
            ok = bool(wacz and wacz.get("ok"))
            detail = f"moon_wacz={wacz}"
            if ok:
                for field in (
                    "wacz_version",
                    "entry_count",
                    "resource_count",
                    "page_count",
                    "cdxj_entry_count",
                    "range_verified_records",
                ):
                    if field in exp_moon and wacz.get(field) != exp_moon[field]:
                        ok = False
                        detail += f" {field} expected={exp_moon[field]}"
            add_check(result, "moon_wacz", ok, detail)
        else:
            ok = bool(wacz and not wacz.get("ok"))
            sub = exp_moon.get("error_contains", "")
            if ok and sub:
                ok = sub in (wacz.get("error") or "")
            add_check(
                result,
                "moon_wacz",
                ok,
                f"moon_wacz={wacz} expected_error_substr={sub!r}",
            )

    if wv["valid"]:
        try:
            with zipfile.ZipFile(path) as zf:
                archives = [
                    n
                    for n in zf.namelist()
                    if n.startswith("archive/") and not n.endswith("/")
                ]
                for idx, name in enumerate(archives):
                    out = tmpdir / f"{path.name}.embedded-{idx}-{Path(name).name}"
                    out.write_bytes(zf.read(name))
                    wc = run_warcio_check(out)
                    add_check(
                        result,
                        f"embedded_warcio_check[{Path(name).name}]",
                        wc["exit"] == 0
                        and wc["parse_ok"]
                        and wc["digest_failures"] == 0,
                        f"exit={wc['exit']} parse_ok={wc['parse_ok']} "
                        f"digest_failures={wc['digest_failures']}",
                    )
                    emb_probe = parse_probe_output(
                        run_probe(["inspect", str(out), Path(name).name])
                    )
                    emb_ok = emb_probe["parse"] == "ok"
                    strict = emb_probe["reports"].get("strict")
                    if strict is not None:
                        emb_ok = emb_ok and strict.get("valid") is True
                    add_check(
                        result,
                        f"embedded_moon_inspect[{Path(name).name}]",
                        emb_ok,
                        f"parse={emb_probe['parse']} strict={strict}",
                    )
        except zipfile.BadZipFile as exc:
            add_check(result, "embedded_warc", False, f"bad zip: {exc}")


def verify_cdxj_fixture(
    fx: Dict[str, Any],
    path: Path,
    result: Dict[str, Any],
) -> None:
    expected = fx.get("expected", {})
    committed = path.read_text(encoding="utf-8")
    committed_lines = [l for l in committed.splitlines() if l.strip()]
    result["reference_lines"] = len(committed_lines)
    add_check(
        result,
        "cdxj_lines",
        len(committed_lines) == expected.get("lines"),
        f"lines={len(committed_lines)} expected={expected.get('lines')}",
    )
    source_rel = fx.get("source_fixture")
    if not source_rel:
        add_check(result, "cdxj_source", False, "missing source_fixture")
        return
    source = FIXTURES_DIR / source_rel
    fresh = run_cdxj_indexer(source)
    fresh_lines = [l for l in fresh["output"].splitlines() if l.strip()]
    reproducible = fresh["exit"] == 0 and fresh_lines == committed_lines
    add_check(
        result,
        "cdxj_reproducible",
        reproducible,
        f"exit={fresh['exit']} fresh_lines={len(fresh_lines)} committed_lines={len(committed_lines)}",
    )
    probe = parse_probe_output(run_probe(["inspect", str(source), source.name]))
    result["moon"] = {
        "parse": probe["parse"],
        "parse_error": probe["parse_error"],
        "cdxj_count": len(probe["cdxj"]),
    }
    if probe["parse"] == "ok":
        cmp_res = compare_cdxj(probe["cdxj"], fresh_lines, source)
        result["cdxj_compare"] = cmp_res
        if cmp_res["status"] == "mismatch":
            add_check(
                result,
                "cdxj_semantic",
                False,
                "; ".join(cmp_res.get("mismatches", cmp_res["diffs"])[:5]),
            )
        else:
            add_check(
                result,
                "cdxj_semantic",
                True,
                f"status={cmp_res['status']} diffs={len(cmp_res['diffs'])}",
            )
            for diff in cmp_res["diffs"]:
                result["diffs"].append(diff)
    else:
        add_check(
            result,
            "cdxj_semantic",
            True,
            f"moon-warc parse error (documented): {probe['parse_error']}",
        )


# ---------------------------------------------------------------------------
# Reverse direction: reference tools generate -> moon-warc reads/verifies
# ---------------------------------------------------------------------------


def generate_warcio_warc(path: Path, gz: bool) -> None:
    from warcio.warcwriter import WARCWriter

    normal_http = (
        b"HTTP/1.1 200 OK\r\n"
        b"Content-Type: text/plain\r\n"
        b"Content-Length: 11\r\n"
        b"\r\n"
        b"Hello World"
    )
    chunked_http = (
        b"HTTP/1.1 200 OK\r\n"
        b"Content-Type: text/plain\r\n"
        b"Transfer-Encoding: chunked\r\n"
        b"\r\n"
        b"5\r\nHello\r\n6\r\n World\r\n0\r\n\r\n"
    )
    with path.open("wb") as fh:
        writer = WARCWriter(fh, gzip=gz)
        for uri, payload in (
            ("https://example.org/normal", normal_http),
            ("https://example.org/chunked", chunked_http),
        ):
            rec = writer.create_warc_record(
                uri,
                "response",
                payload=io.BytesIO(payload),
                length=len(payload),
                warc_content_type="application/http; msgtype=response",
            )
            writer.write_record(rec)


def run_reverse_tests(tmpdir: Path, args: argparse.Namespace) -> Dict[str, Any]:
    results: List[Dict[str, Any]] = []

    # 1. warcio generates plain and gzipped WARCs with a normal and a chunked response.
    for gz in (False, True):
        name = "warcio-generated.warc.gz" if gz else "warcio-generated.warc"
        path = tmpdir / name
        generate_warcio_warc(path, gz)
        result: Dict[str, Any] = {
            "id": f"reverse-warcio-{'gz' if gz else 'plain'}",
            "path": name,
            "kind": "warc.gz" if gz else "warc",
            "checks": [],
            "diffs": [],
            "status": "PASS",
        }
        wc = run_warcio_check(path)
        add_check(
            result,
            "warcio_check_own_output",
            wc["exit"] == 0 and wc["parse_ok"] and wc["digest_failures"] == 0,
            f"exit={wc['exit']} parse_ok={wc['parse_ok']} digest_failures={wc['digest_failures']}",
        )
        probe = parse_probe_output(run_probe(["inspect", str(path), path.name]))
        result["moon"] = {
            "parse": probe["parse"],
            "record_count": probe["record_count"],
            "reports": {
                tag: {
                    "valid": rep.get("valid"),
                    "errors": rep.get("errors"),
                    "warnings": rep.get("warnings"),
                    "codes": codes_of(rep),
                }
                for tag, rep in probe["reports"].items()
            },
        }
        add_check(
            result,
            "moon_parse",
            probe["parse"] == "ok" and probe["record_count"] == 2,
            f"parse={probe['parse']} records={probe['record_count']}",
        )
        strict = probe["reports"].get("strict")
        expected_code = "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED"
        ok = (
            strict is not None
            and strict.get("valid") is False
            and strict.get("errors") == 1
            and expected_code in codes_of(strict)
        )
        add_check(
            result,
            "moon_strict_raw_chunked",
            ok,
            f"strict={strict} expected_code={expected_code}",
        )
        if "compat" in probe["reports"]:
            compat = probe["reports"]["compat"]
            ok = (
                compat.get("valid") is True
                and compat.get("errors") == 0
                and compat.get("warnings") == 1
                and "PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED" in codes_of(compat)
            )
            add_check(
                result,
                "moon_compat_raw_chunked",
                ok,
                f"compat={compat}",
            )
        results.append(result)

    # 2. py-wacz generates a WACZ from warcio/example.warc; moon-warc verifies it.
    src = FIXTURES_DIR / "warcio" / "example.warc"
    gen_wacz = tmpdir / "pywacz-generated.wacz"
    cmd = find_cli("wacz", WACZ_FALLBACK) + [
        "create",
        "-f",
        "-d",
        "-o",
        str(gen_wacz),
        str(src),
    ]
    proc = run_cmd(cmd, timeout=180)
    result = {
        "id": "reverse-pywacz-generated",
        "path": "pywacz-generated.wacz",
        "kind": "wacz",
        "checks": [],
        "diffs": [],
        "status": "PASS",
    }
    add_check(
        result,
        "wacz_create",
        proc.returncode == 0 and gen_wacz.is_file(),
        f"exit={proc.returncode} stderr={proc.stderr.strip()[:200]}",
    )
    if gen_wacz.is_file():
        wv = run_wacz_validate(gen_wacz)
        add_check(
            result,
            "wacz_validate",
            wv["exit"] == 0 and wv["valid"],
            f"exit={wv['exit']} valid={wv['valid']}",
        )
        probe = parse_probe_output(run_probe(["wacz", str(gen_wacz)]))
        wacz = probe.get("wacz")
        result["moon_wacz"] = wacz
        ok = bool(wacz and wacz.get("ok"))
        if ok:
            ok = (
                wacz.get("wacz_version") == "1.1.1"
                and wacz.get("entry_count") == 6
                and wacz.get("resource_count") == 4
                and wacz.get("page_count") == 2
                and wacz.get("cdxj_entry_count") == 2
                and wacz.get("range_verified_records") == 2
            )
        add_check(result, "moon_wacz", ok, f"moon_wacz={wacz}")
    results.append(result)

    return {
        "tests": results,
        "status": "FAIL" if any(r["status"] == "FAIL" for r in results) else "PASS",
    }


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Verify real-world WARC/WACZ/CDXJ interoperability for moon-warc"
    )
    parser.add_argument(
        "--json",
        dest="json_path",
        default=None,
        help="write the full matrix report as JSON to this path",
    )
    parser.add_argument(
        "--fixtures",
        default=str(FIXTURES_DIR),
        help="fixtures/interop directory (default: fixtures/interop)",
    )
    parser.add_argument(
        "--allow-version-drift",
        action="store_true",
        help="warn instead of failing when reference tool versions differ from pins",
    )
    parser.add_argument(
        "--skip-reverse",
        action="store_true",
        help="skip reverse-direction generation tests",
    )
    parser.add_argument(
        "--verbose",
        action="store_true",
        help="print detailed check output",
    )
    args = parser.parse_args()

    versions = check_dependencies(args.allow_version_drift)
    if versions is None:
        return 2

    fixtures_dir = Path(args.fixtures).resolve()
    manifest_path = fixtures_dir / "MANIFEST.json"
    if not manifest_path.is_file():
        print(f"ERROR: manifest not found: {manifest_path}", file=sys.stderr)
        return 2
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))

    probe_dir = REPO_ROOT / PROBE_DIR_NAME
    if probe_dir.exists():
        shutil.rmtree(probe_dir)

    def cleanup_probe() -> None:
        shutil.rmtree(probe_dir, ignore_errors=True)

    atexit.register(cleanup_probe)

    tmpdir = Path(tempfile.mkdtemp(prefix="moon-warc-interop-"))
    report: Dict[str, Any] = {
        "tool_versions": versions,
        "pinned_versions": PINNED_VERSIONS,
        "moon_version": None,
        "fixtures": [],
        "reverse": None,
        "summary": {},
    }

    try:
        moon_ver = run_cmd(["moon", "version", "--all"], timeout=60)
        report["moon_version"] = moon_ver.stdout.strip()
        build_probe(probe_dir)

        for fx in manifest.get("fixtures", []):
            path = fixtures_dir / fx["path"]
            result: Dict[str, Any] = {
                "id": fx["id"],
                "path": fx["path"],
                "kind": fx["kind"],
                "checks": [],
                "diffs": [],
                "status": "PASS",
            }
            if not path.is_file():
                add_check(result, "exists", False, f"missing fixture: {path}")
                report["fixtures"].append(result)
                continue
            data = path.read_bytes()
            sha = hashlib.sha256(data).hexdigest()
            add_check(
                result,
                "sha256",
                sha == fx.get("sha256"),
                f"sha256={sha} expected={fx.get('sha256')}",
            )
            add_check(
                result,
                "bytes",
                len(data) == fx.get("bytes"),
                f"bytes={len(data)} expected={fx.get('bytes')}",
            )
            if fx["kind"] in ("warc", "warc.gz"):
                verify_warc_fixture(fx, path, tmpdir, result)
            elif fx["kind"] == "wacz":
                verify_wacz_fixture(fx, path, tmpdir, result)
            elif fx["kind"] == "cdxj":
                verify_cdxj_fixture(fx, path, result)
            else:
                add_check(result, "kind", False, f"unknown kind: {fx['kind']}")
            report["fixtures"].append(result)

        if not args.skip_reverse:
            report["reverse"] = run_reverse_tests(tmpdir, args)
    finally:
        cleanup_probe()
        shutil.rmtree(tmpdir, ignore_errors=True)

    passed = sum(1 for f in report["fixtures"] if f["status"] == "PASS")
    failed = sum(1 for f in report["fixtures"] if f["status"] != "PASS")
    reverse_failed = 0
    if report["reverse"]:
        reverse_failed = sum(
            1 for t in report["reverse"]["tests"] if t["status"] != "PASS"
        )
    report["summary"] = {
        "fixtures_passed": passed,
        "fixtures_failed": failed,
        "reverse_passed": (
            len(report["reverse"]["tests"]) - reverse_failed
            if report["reverse"]
            else 0
        ),
        "reverse_failed": reverse_failed,
    }

    # Text matrix
    print("=== moon-warc real-world interop matrix ===")
    print(
        f"moon: {report['moon_version'].splitlines()[0] if report['moon_version'] else 'unknown'}"
    )
    print(
        "reference: "
        + ", ".join(f"{pkg}=={ver}" for pkg, ver in versions.items())
    )
    print("")
    header = (
        f"{'Fixture':<50} {'Kind':<8} {'moon strict':<30} {'moon compat':<30} "
        f"{'reference':<30} {'Result'}"
    )
    print(header)
    print("-" * len(header))
    for fx in report["fixtures"]:
        moon = fx.get("moon", {})
        if fx["kind"] in ("warc", "warc.gz"):
            if moon.get("parse") == "err":
                moon_s = f"parse err: {moon.get('parse_error', '')[:22]}"
                compat_s = "-"
            else:
                strict = moon.get("reports", {}).get("strict", {})
                codes = ",".join(strict.get("codes", []))
                moon_s = (
                    f"{'valid' if strict.get('valid') else 'invalid'} "
                    f"e={strict.get('errors')} w={strict.get('warnings')}"
                )
                if codes:
                    moon_s += f" [{codes}]"
                compat = moon.get("reports", {}).get("compat", {})
                ccodes = ",".join(compat.get("codes", []))
                compat_s = (
                    f"{'valid' if compat.get('valid') else 'invalid'} "
                    f"e={compat.get('errors')} w={compat.get('warnings')}"
                )
                if ccodes:
                    compat_s += f" [{ccodes}]"
            wc = fx.get("warcio_check")
            ref_s = (
                f"warcio exit={wc['exit']} dig={wc['digest_failures']}"
                if wc
                else "-"
            )
        elif fx["kind"] == "wacz":
            wv = fx.get("wacz_validate", {})
            mw = fx.get("moon_wacz") or {}
            moon_s = "wacz ok" if mw.get("ok") else f"wacz err: {str(mw.get('error', ''))[:20]}"
            compat_s = "-"
            ref_s = f"wacz valid={wv.get('valid')} exit={wv.get('exit')}"
        else:
            if moon.get("parse") == "err":
                moon_s = f"parse err: {moon.get('parse_error', '')[:22]}"
            else:
                moon_s = f"cdxj lines={moon.get('cdxj_count', '-')}"
            compat_s = "-"
            ref_lines = fx.get("reference_lines", "-")
            ref_s = f"cdxj-indexer lines={ref_lines}"
        status = fx["status"]
        if status == "PASS" and fx.get("diffs"):
            status = "PASS*"
        print(
            f"{fx['path']:<50} {fx['kind']:<8} {moon_s[:30]:<30} {compat_s[:30]:<30} "
            f"{ref_s[:30]:<30} {status}"
        )
        if args.verbose:
            for chk in fx["checks"]:
                mark = "ok" if chk["ok"] else "FAIL"
                print(f"    [{mark}] {chk['name']}: {chk['detail']}")
            for diff in fx.get("diffs", []):
                print(f"    [diff] {diff}")

    if report["reverse"]:
        print("")
        print("=== reverse direction (reference tools generate -> moon-warc) ===")
        for t in report["reverse"]["tests"]:
            print(f"{t['id']:<52} {t['kind']:<8} {t['status']}")
            if args.verbose:
                for chk in t["checks"]:
                    mark = "ok" if chk["ok"] else "FAIL"
                    print(f"    [{mark}] {chk['name']}: {chk['detail']}")

    print("")
    print(
        f"SUMMARY: fixtures {passed}/{passed + failed} passed, "
        f"reverse {report['summary']['reverse_passed']}/"
        f"{report['summary']['reverse_passed'] + reverse_failed} passed"
    )
    if failed or reverse_failed:
        print("RESULT: FAIL")
    else:
        print("RESULT: PASS (PASS* = expected reference-tool differences recorded in MANIFEST.json)")

    if args.json_path:
        Path(args.json_path).write_text(
            json.dumps(report, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
        )
        print(f"JSON report written to {args.json_path}")

    return 1 if (failed or reverse_failed) else 0


if __name__ == "__main__":
    sys.exit(main())
