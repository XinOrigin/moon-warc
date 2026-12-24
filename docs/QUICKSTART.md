# Quickstart — real-file CLI

`moon-warc` ships a real-file CLI in `cmd/moon-warc` (targets `native`, `js`, `wasm`; `wasm-gc` is excluded so it does not affect the four-target library test matrix). It reads `.warc`, `.warc.gz`, and `.wacz` files in 64 KiB chunks for WARC streams and never loads a whole archive into memory for `inspect`.

Requirements: `moon 0.1.20261218` / `moonc v1.0.0-rc3+59b6157b9` (minimum supported: rc3). From the repository root:

```bash
export PATH="$HOME/.moon/bin:$PATH"
```

## 1. Inspect a real archive

```bash
moon run cmd/moon-warc --target native -- inspect docs/sample-cli.warc.gz
moon run cmd/moon-warc --target native -- inspect docs/sample-cli.warc.gz --json
```

`docs/sample-cli.warc.gz` is a 4-record sample (`warcinfo`, `request`, 2 × `response`, one cleanable HTML page). `inspect` reports format, record count, type distribution, and offset summary. It also accepts `docs/sample-cli.warc` and `docs/sample-timemachine.wacz`.

## 2. Validate ISO 28500 conformance

```bash
moon run cmd/moon-warc --target native -- validate docs/sample-cli.warc.gz --json
```

- Default is `--strict` (ISO 28500 conformance; known producer quirks are errors).
- `--compat` delegates to the library `ValidationOptions::compat()` profile and downgrades only documented producer quirks to explicit warnings: raw-chunked `WARC-Payload-Digest` (`PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED`), stale HTTP `Content-Length` raw-body digests (`PAYLOAD_DIGEST_MATCHES_RAW_BODY`), versionless request lines (`HTTP_REQUEST_LINE_WITHOUT_VERSION`), and truncated archive prefixes (`TRUNCATED_ARCHIVE`, never treated as complete). Structural corruption (bad version, `Content-Length`, header, CRC mismatch, limit exceeded) remains an error.
- Exit codes: `0` valid, `1` validation/verification/data error, `2` usage or I/O error.

## 3. Package as WACZ 1.1.1 and verify

```bash
moon run cmd/moon-warc --target native -- pack docs/sample-cli.warc.gz -o /tmp/sample-cli.wacz
moon run cmd/moon-warc --target native -- verify /tmp/sample-cli.wacz --json
```

`pack` writes a `PKWARE STORE` WACZ 1.1.1 archive with `datapackage.json`, `datapackage-digest.json`, `pages/pages.jsonl`, and `indexes/index.cdxj`. `verify` checks the container, manifests (SHA-256 or MD5), CDXJ, and WARC byte ranges. A `.warc` input is encoded to multi-member `.warc.gz` first so compressed offsets match the index.

## 4. Remote HTTP 206 replay

```bash
# Replay the latest capture of the first pages.jsonl entry (real live sample)
moon run cmd/moon-warc --target native -- replay https://xinorigin.github.io/moon-warc/sample-timemachine.wacz --tail-bytes 2048

# Pick a target URL / timestamp, save the raw body, and print JSON stats
moon run cmd/moon-warc --target native -- replay <wacz-url> \
  --url https://moonbit-archive.org/index.html \
  --timestamp 20261204080000 \
  --tail-bytes 2048 -o body.html --json
```

- Options: `--url <target-url>` (default: first page in `pages.jsonl`), `--timestamp <ts>` (default: latest capture for that URL; `--date` is an alias), `--tail-bytes <n>` (ZIP tail probe size, default `65664`; small archives can use `2048`), `-o <out>` (write the raw response body), `--json`.
- Measured on the live sample (`--tail-bytes 2048`, native and js identical): 7 HTTP 206 Range requests, 3 RTTs, 6,425 of 56,113 B fetched (88.5% saved), replaying `https://moonbit-archive.org/index.html` @ `20261204080000` as HTTP 200 `text/html` 1,103 B.
- Exit codes: `0` success; `1` remote WACZ verification/index/replay failure (e.g. URL not in CDXJ); `2` usage, network, or I/O error (e.g. 404, server without Range support).
- Implementation: `WaczRemoteSession` (Sans-IO 206 state machine) + `moonbitlang/core/async/http`; requests send `Accept-Encoding: identity` so CDNs do not gzip Range responses and break `Content-Range` offsets.

## 5. Directory batch mode

```bash
# Recursively scan a directory (.warc / .warc.gz / .wacz, hidden files skipped) or pass multiple files
moon run cmd/moon-warc --target native -- inspect <dir-or-files...> --json
moon run cmd/moon-warc --target native -- validate <dir-or-files...> --strict --json
moon run cmd/moon-warc --target native -- validate <dir-or-files...> --compat --json
moon run cmd/moon-warc --target native -- clean <dir-or-files...> -o corpus.jsonl --json
```

- Single-file behavior and JSON shape are unchanged; multiple files or a directory enter batch mode:
  - `inspect --json`: `{"files": [...], "summary": {"files", "ok", "failed", "records", "total_bytes"}}`
  - `validate --json`: `{"files": [...], "summary": {"files", "valid", "invalid", "failed", "error_count", "warning_count"}}`
  - `clean --json`: `{"output", "files": [...], "file_count", "records", "kept_documents", "dropped": {...}, "jsonl_bytes"}`; all inputs are merged into one JSONL with cross-file deduplication.
- Batch exit codes: any file I/O error → `2`; otherwise any invalid/failed file → `1`; all pass → `0`; empty directory (no archive files) → `2`.
- Text mode prints one block per file plus a trailing `Summary:` line.

## More commands

```bash
# CDXJ (default) or CDX-11 index
moon run cmd/moon-warc --target native -- index docs/sample-cli.warc.gz --format cdxj
moon run cmd/moon-warc --target native -- index docs/sample-cli.warc --format cdx11 -o /tmp/out.cdx

# Clean HTML captures into corpus JSONL
moon run cmd/moon-warc --target native -- clean docs/sample-cli.warc.gz -o /tmp/corpus.jsonl --json

# Help and version
moon run cmd/moon-warc --target native -- --help
moon run cmd/moon-warc --target native -- --version
```

## Use as a library

```bash
moon add XinOrigin/moon_warc
```

In your package's `moon.pkg`:

```moonbit nocheck
///|
import {
  "XinOrigin/moon_warc" @warc,
}
```

Then call the root facade (`parse_archive`, `validate_archive`, `build_cdxj_index`, `package_wacz`, `verify_wacz`, `build_corpus`, …). The three executable doc-tests in [README.mbt.md](../README.mbt.md) are compiled by `moon test`.

## Verify the CLI locally

```bash
bash scripts/verify_cli.sh
```

This runs the CLI smoke matrix on both `native` and `js` targets, including exit-code checks, corrupt-archive rejection, a local Python Range server (206 / 404 / non-Range 200), replay, batch mode, and compat classification. CI runs the same script on `ubuntu-latest`.

## Verify docs, gates, and verification models

```bash
python3 tools/gates/check_docs.py --check-actual-tests   # docs budgets/links/numbers vs static test blocks
python3 tools/gates/check_notice.py                      # NOTICE/LICENSE parity + 0-import Wasm
python3 tools/gates/check_package.py                     # moon package --list hygiene
python3 tools/gates/check_bench.py                       # 10/10 native benchmarks + regression baseline
bash verification/formal/run.sh                          # executable formal models + z3 proofs + mutation self-test
python3 verification/concurrency/check_all.py            # remote 206 session / segment / gzip stream models
bash verification/invariants/core/run.sh                 # core package implicit invariants
bash verification/invariants/pipeline/run.sh             # pipeline/validate/corpus/CLI invariants
```

The MCP-first v0.9 architecture freeze lives in [`docs/mcp/`](mcp/README.md); the TypeScript stdio spike is in [`mcp/`](../mcp/README.md) (`cd mcp && npm ci && npm run build && npm test`, 27 tests).
