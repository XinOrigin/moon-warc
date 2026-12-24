---
name: moon-warc
description: Use when working with WARC, WARC.GZ, WACZ 1.1.1, CDXJ/SURT indexes, HTTP 206 remote replay, or FineWeb-style web-corpus cleaning in MoonBit. Covers the moon-warc CLI and library APIs, strict/compat validation, WACZ pack/verify, and interoperability checks.
---

# moon-warc

`XinOrigin/moon_warc` is a pure-MoonBit, zero-third-party-dependency toolkit for
ISO 28500 WARC 1.0/1.1, multi-member `.warc.gz`, WACZ 1.1.1, CDXJ/SURT,
HTTP 206 remote replay, and FineWeb-inspired web-corpus cleaning. It builds on
`wasm`, `wasm-gc`, `js`, and `native`.

Use this skill when a task involves reading, validating, indexing, packaging,
replaying, or cleaning web archives in MoonBit. Do not use it for writing a
crawler or for ARC parsing (out of scope; WARC/0.17 is supported; lenient parsing reports
`PARSE_ERROR`).

## Quick start (CLI)

```bash
# inspect / validate / index / pack / verify / clean
moon run cmd/moon-warc --target native -- inspect docs/sample-cli.warc.gz
moon run cmd/moon-warc --target native -- validate docs/sample-cli.warc.gz --json
moon run cmd/moon-warc --target native -- index docs/sample-cli.warc.gz --format cdxj
moon run cmd/moon-warc --target native -- pack docs/sample-cli.warc.gz -o /tmp/sample.wacz
moon run cmd/moon-warc --target native -- verify /tmp/sample.wacz --json
moon run cmd/moon-warc --target native -- clean docs/sample-cli.warc.gz -o /tmp/corpus.jsonl --json
```

Exit codes: `0` success/valid, `1` validation/verification/data error, `2`
usage or I/O error. `--json` output is parseable on both success and failure.
`--strict` is the default; `--compat` downgrades only documented producer quirks
(raw-chunked `WARC-Payload-Digest` and truncated-archive prefix) to warnings and
never treats an incomplete archive as complete.

## Library usage

```bash
moon add XinOrigin/moon_warc
```

```text
import {
  "XinOrigin/moon_warc" @warc,
}
```

Key root APIs:

- Parsing: `parse_archive`, `parse_archive_gz`, `scan_archive`,
  `scan_archive_gz`, `new_reader`, `new_gz_reader`.
- Validation: `validate_archive`, `validate_archive_with_options`,
  `validate_archive_compat`, `parse_archive_lenient`,
  `parse_archive_gz_lenient`.
- Indexing: `build_cdxj_index`, `export_cdx11`, `export_jsonl`.
- WACZ: `package_wacz`, `verify_wacz`, `build_wacz_manifests`,
  `build_wacz_pages_jsonl`.
- Remote 206: `new_remote_wacz_session`, `simulate_remote_wacz_replay`.
- Corpus: `build_corpus`, `export_corpus_jsonl`, `new_corpus_pipeline`,
  `extract_html_text`, `simhash64`, `minhash_signature`.
- Capture helpers: `record_http_exchange`, `record_http_exchange_gz`.

Subpackages such as `XinOrigin/moon_warc/corpus` and
`XinOrigin/moon_warc/pipeline` can be imported directly for their types.

## Invariants and pitfalls

- **SURT/CDXJ ordering uses lexical comparison**, not MoonBit `String::compare`
  (which is shortlex). Use the library's index APIs instead of sorting strings
  yourself.
- **`WARC-Payload-Digest` for HTTP responses** is computed over the decoded
  entity body (after HTTP headers and chunked decoding), not the raw block.
  `WARC-Block-Digest` covers the full block bytes.
- **Revisit records** may omit `WARC-Refers-To`; the validator resolves digests
  by payload URI and timestamp. Do not skip digest checks for revisits.
- **Packing a plain `.warc` as WACZ** requires re-parsing the encoded
  `.warc.gz` so CDXJ offsets match compressed member offsets. Prefer
  `moon-warc pack` or `package_wacz` on records parsed from the `.warc.gz`.
- **Truncated archives** must fail closed in strict mode; use lenient parsing
  only when you explicitly handle `complete == false` and the
  `TRUNCATED_ARCHIVE` / `PARSE_ERROR` diagnostic.
- **Target support**: library packages support `wasm`, `wasm-gc`, `js`, and
  `native`; `cmd/moon-warc` supports `native`, `js`, and `wasm` (its file I/O
  uses `core/async/fs` on native/wasm and Node `fs` on JS).
- **Zero dependencies**: do not add third-party packages to a consumer project
  just to use `moon-warc`; only `moonbitlang/core` is needed.

## Verification

```bash
moon check --warn-list '@a' --target all
moon test --warn-list '@a' --target all
python3 scripts/verify_interop.py   # warcio / py-wacz / cdxj-indexer fixtures
bash scripts/verify_cli.sh          # CLI smoke on native + js
```

For ecosystem examples, see `docs/ECOSYSTEM.md`, `docs/COMMON_CRAWL.md`,
`docs/REPLAYWEB.md`, and `docs/CONSUMER.md` in the moon-warc repository.
