# Quickstart — 3 real-file commands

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
- `--compat` downgrades only the documented producer quirks to explicit warnings: raw-chunked `WARC-Payload-Digest` (`PAYLOAD_DIGEST_MATCHES_RAW_CHUNKED`) and truncated archive prefixes (`TRUNCATED_ARCHIVE`, never treated as complete).
- Exit codes: `0` valid, `1` validation/verification/data error, `2` usage or I/O error.

## 3. Package as WACZ 1.1.1 and verify

```bash
moon run cmd/moon-warc --target native -- pack docs/sample-cli.warc.gz -o /tmp/sample-cli.wacz
moon run cmd/moon-warc --target native -- verify /tmp/sample-cli.wacz --json
```

`pack` writes a `PKWARE STORE` WACZ 1.1.1 archive with `datapackage.json`, `datapackage-digest.json`, `pages/pages.jsonl`, and `indexes/index.cdxj`. `verify` checks the container, manifests, CDXJ, and WARC byte ranges. A `.warc` input is encoded to multi-member `.warc.gz` first so compressed offsets match the index.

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

This runs the CLI smoke matrix on both `native` and `js` targets, including exit-code checks and corrupt-archive rejection. CI runs the same script on `ubuntu-latest`.
