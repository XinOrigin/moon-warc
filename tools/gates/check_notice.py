#!/usr/bin/env python3
"""Apache-2.0 4(d) NOTICE parity, JS bundle header, and zero-import Wasm checks."""

from __future__ import annotations

import argparse
import re
import shutil
import subprocess
import sys
from pathlib import Path

REQUIRED_CORE_LINES = (
    "International Digital Economy Academy",
    "The Go Authors",
    "Redistribution and use in source and binary forms",
    "THIS SOFTWARE IS PROVIDED",
)

WASM_IMPORT_CHECK = """
const fs = require("fs");
for (const p of ["docs/moon_warc_arena_gc.wasm", "docs/moon_warc_arena_wasm.wasm"]) {
  const m = new WebAssembly.Module(fs.readFileSync(p));
  const imps = WebAssembly.Module.imports(m);
  if (imps.length !== 0) {
    throw new Error(p + " has non-zero imports: " + JSON.stringify(imps));
  }
}
"""


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=str(Path(__file__).resolve().parents[2]))
    parser.add_argument("--skip-wasm", action="store_true")
    args = parser.parse_args()
    root = Path(args.root).resolve()
    errors: list[str] = []

    notice_path = root / "NOTICE"
    if not notice_path.is_file():
        print("[error] missing NOTICE", file=sys.stderr)
        return 1
    root_notice = notice_path.read_text(encoding="utf-8")
    m = re.search(
        r"BEGIN UPSTREAM `moonbitlang/core` NOTICE.*?={10,}\n(.*?)\n={10,}\nEND UPSTREAM",
        root_notice,
        re.S,
    )
    if not m:
        errors.append("NOTICE: missing upstream moonbitlang/core NOTICE block")
        core_block = ""
    else:
        core_block = m.group(1).strip()
        for req in REQUIRED_CORE_LINES:
            if req not in core_block:
                errors.append(f"NOTICE: upstream block missing {req!r}")

    docs_notice = root / "docs/NOTICE"
    if not docs_notice.is_file() or docs_notice.read_text(encoding="utf-8") != root_notice:
        errors.append("docs/NOTICE differs from root NOTICE")
    docs_license = root / "docs/LICENSE"
    root_license = root / "LICENSE"
    if not docs_license.is_file() or not root_license.is_file():
        errors.append("missing LICENSE or docs/LICENSE")
    elif docs_license.read_bytes() != root_license.read_bytes():
        errors.append("docs/LICENSE differs from root LICENSE")

    js_path = root / "docs/moon_warc_web.js"
    if not js_path.is_file():
        errors.append("missing docs/moon_warc_web.js")
    elif core_block:
        js_head = "\n".join(js_path.read_text(encoding="utf-8").splitlines()[:220])
        for line in core_block.splitlines():
            expected = (" * " + line.replace("*/", "* /")) if line else " *"
            if expected not in js_head:
                errors.append(f"JS bundle header missing verbatim notice line: {expected!r}")
                break

    if not args.skip_wasm:
        node = shutil.which("node")
        if not node:
            errors.append("node not found in PATH (required for Wasm import check; use --skip-wasm to skip)")
        else:
            proc = subprocess.run(
                [node, "-e", WASM_IMPORT_CHECK],
                cwd=root,
                capture_output=True,
                text=True,
            )
            if proc.returncode != 0:
                errors.append(f"Wasm zero-import check failed: {(proc.stderr or proc.stdout).strip()}")

    for err in errors:
        print(f"[error] {err}", file=sys.stderr)
    if errors:
        print(f"notice gates failed: {len(errors)} error(s)", file=sys.stderr)
        return 1
    suffix = " (wasm import check skipped)" if args.skip_wasm else ""
    print(f"notice gates passed: NOTICE/LICENSE parity, JS header, zero-import Wasm{suffix}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
