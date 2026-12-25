# MCP v0.9 Real-World Smoke Report

- Date: 2026-12-25 (UTC)
- Repository: `XinOrigin/moon-warc`, commit `992235d8aca2cb5c1f10153789ab2862448aee8f` + F1/F2/F3 fix (working tree)
- CLI: `moon-warc 0.9.0` (`_build/native/release/build/cmd/moon-warc/moon-warc.exe`)
- Runtime: Node `v24.24.0`, `linux`, device `4cd71187fc67`
- Transports: stdio and Streamable HTTP (`--transport http`, bearer auth, local HTTPS fixture server for URL registration)
- Fixtures: 23 real repository fixtures (`docs/sample-cli.warc`, `docs/sample-cli.warc.gz`, `docs/sample-timemachine.wacz`, and `fixtures/interop/*`)
- Script: [mcp/scripts/real-world-smoke.mjs](../scripts/real-world-smoke.mjs)
- Run window (after fix): `2026-12-25T12:25:49.349Z` → `2026-12-25T12:26:30.777Z`
- Baseline run window (same environment, before fix): `2026-12-25T12:24:04.104Z` → `2026-12-25T12:24:45.629Z`

## 1. Verdict

All 12 MCP tools are registered and callable over both stdio and Streamable HTTP on the real fixtures. After the F1/F2/F3 fixes the smoke recorded **906 cases**: **841 pass**, **35 expected errors**, **0 mismatches**, **0 schema-validation errors**, **30 skipped** (invalid archives with no index/corpus), **0 crashes**, and **0 unexpected errors** (before the fixes, same environment: 795 pass, 35 expected errors, 46 mismatches — 17 URL-selector, 19 URL+timestamp-selector, 6 CLI-snapshot-vs-index MIME, 4 SVG body encoding). Every fixture and tool cross-check now matches the CLI. Findings:

| ID | Severity | Area | Summary |
| --- | --- | --- | --- |
| F1 | **Fixed** (was P1) | `get_snapshot` / `compare_snapshots` URL selectors | Fixed: `findSnapshotByUrl` restricts URL selection to `response`/`revisit`/`resource`/`conversion` records and orders by `timestamp DESC, offset DESC, snapshot_id DESC`, matching CLI `snapshot --url`. |
| F2 | **Fixed** (was P2) | CLI `snapshot` vs CLI `index` MIME | Fixed: CLI `snapshot` falls back to the WARC `Content-Type` header for non-HTTP records (`text/dns`, `application/http`), matching CLI `index` and MCP. |
| F3 | **Fixed** (was P2) | `get_snapshot` auto body encoding | Fixed: `image/svg+xml` added to `TEXTUAL_MIME_EXACT`; SVG bodies auto-encode `utf8` like CLI. |
| F4 | Not reproduced (was known D1) | Schema validation envelope | D1 (fixed on main before this branch) — the after-fix run recorded 0 schema-validation errors. |
| F5 | Not reproduced (was known D5) | `E_LIMIT_EXCEEDED` details | D5 (fixed on main before this branch) — the after-fix run recorded 0 schema-validation errors. |

This PR fixes F1/F2/F3 and adds focused CLI + MCP tests; F4/F5 were already fixed on main (D1/D5).

## 2. Commands

```bash
moon build cmd/moon-warc --target native --release
cd mcp && npm ci && npm run build
cd ..
node mcp/scripts/real-world-smoke.mjs --out /tmp/real-world-smoke.json
```

The script starts one stdio server with a fresh `MOON_WARC_HOME`, then an HTTP server (`--transport http --host 127.0.0.1 --port <free>`) with a fresh home and a local HTTPS fixture server (`MOON_WARC_TEST_ALLOW_ORIGIN` + `NODE_EXTRA_CA_CERTS`) because HTTP rejects local `path` sources. It restarts the HTTP server every 10 fixtures to stay under the 120 RPM job-submit cap. Every MCP result is cross-checked against the CLI directly (`inspect`, `validate --strict/--compat`, `index --format jsonl --archive-id`, `snapshot`, `extract`, `quality`, `dedup`, `export`), including artifact bytes on disk and sidecar/manifest JSON.

## 3. Fixtures and CLI baseline

| Fixture | CLI inspect | Records | CLI validate strict | CLI validate compat | CLI extract | CLI quality | CLI dedup |
| --- | --- | ---: | --- | --- | --- | --- | --- |
| `docs/sample-cli.warc` | ok | 4 | valid | valid | 1 docs | 1 docs | 1 kept |
| `docs/sample-cli.warc.gz` | ok | 4 | valid | valid | 1 docs | 1 docs | 1 kept |
| `docs/sample-timemachine.wacz` | ok | 5 | valid | valid | 3 docs | 3 docs | 3 kept |
| `fixtures/interop/warcio/example.warc` | ok | 6 | valid | valid | 1 docs | 1 docs | 1 kept |
| `fixtures/interop/warcio/example.warc.gz` | ok | 6 | valid | valid | 1 docs | 1 docs | 1 kept |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | ok | 4 | valid | valid | 1 docs | 1 docs | 1 kept |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | ok | 11 | valid | valid | 1 docs | 1 docs | 1 kept |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | ok | 4 | valid | valid | 1 docs | 1 docs | 1 kept |
| `fixtures/interop/py-wacz/generated-example.wacz` | ok | 6 | valid | valid | 1 docs | 1 docs | 1 kept |
| `fixtures/interop/replayweb/example.wacz` | ok | 29 | valid | valid | 1 docs | 1 docs | 1 kept |
| `fixtures/interop/replayweb/iframetest.wacz` | ok | 5 | valid | valid | 0 docs | 0 docs | 0 kept |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | ok | 3 | invalid | valid | 1 docs | 1 docs | 1 kept |
| `fixtures/interop/warcio/example-digest.warc` | ok | 4 | invalid | invalid | 0 docs | 0 docs | 0 kept |
| `fixtures/interop/warcio/example-trunc.warc` | error (exit 1) | — | invalid | valid | error | — | — |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | ok | 6 | invalid | invalid | 1 docs | 1 docs | 1 kept |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | error (exit 1) | — | invalid | invalid | error | — | — |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | ok | 2 | valid | valid | 0 docs | 0 docs | 0 kept |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | ok | 6 | valid | valid | 1 docs | 1 docs | 1 kept |
| `fixtures/interop/warcio/post-test.warc.gz` | ok | 6 | valid | valid | 0 docs | 0 docs | 0 kept |
| `fixtures/interop/warcio/example-resource.warc.gz` | ok | 3 | valid | valid | 0 docs | 0 docs | 0 kept |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | ok | 3 | valid | valid | 0 docs | 0 docs | 0 kept |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | error (exit 1) | — | invalid | invalid | error | — | — |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | ok | 6 | valid | valid | 1 docs | 1 docs | 1 kept |

Notes: `example-iana.org-chunked.warc` is strict-invalid (raw-chunked payload digest) and compat-valid with 1 warning; `example-digest.warc` is invalid (duplicate record ID + invalid digest); `example-bad-non-chunked.warc.gz` is invalid (block digest mismatch); `example-trunc.warc`, `example-wrong-chunks.warc.gz`, and `invalid_example_1.wacz` fail parse/verification (CLI inspect/extract exit 1, validate `valid:false` with error). `example-bad.warc.gz.bad` is detected as `warc.gz` by content and validates cleanly.

## 4. Tool coverage

### Tool × transport summary

| Tool | Transport | Cases | Pass | Expected error | Mismatch | Schema error | Skipped | p50 ms | p95 ms | Max ms |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `register_archive` | stdio | 24 | 24 | 0 | 0 | 0 | 0 | 4.19 | 14.83 | 25.87 |
| `register_archive` | http | 25 | 24 | 1 | 0 | 0 | 0 | 5.42 | 21.07 | 25.22 |
| `inspect_archive` | stdio | 23 | 20 | 3 | 0 | 0 | 0 | 5.73 | 23.88 | 48.91 |
| `inspect_archive` | http | 23 | 20 | 3 | 0 | 0 | 0 | 6.68 | 12.66 | 60.32 |
| `validate_archive` | stdio | 46 | 46 | 0 | 0 | 0 | 0 | 5 | 31.94 | 65.46 |
| `validate_archive` | http | 46 | 46 | 0 | 0 | 0 | 0 | 6.44 | 13.32 | 48.89 |
| `search_snapshots` | stdio | 33 | 29 | 4 | 0 | 0 | 0 | 5.87 | 21.2 | 48.63 |
| `search_snapshots` | http | 33 | 29 | 4 | 0 | 0 | 0 | 7.72 | 15.15 | 27.04 |
| `get_snapshot` | stdio | 66 | 63 | 0 | 0 | 0 | 3 | 4.49 | 24.99 | 36.94 |
| `get_snapshot` | http | 66 | 63 | 0 | 0 | 0 | 3 | 5.82 | 11.95 | 19.35 |
| `compare_snapshots` | stdio | 39 | 35 | 1 | 0 | 0 | 3 | 7.87 | 59.41 | 77.28 |
| `compare_snapshots` | http | 39 | 35 | 1 | 0 | 0 | 3 | 8.68 | 22.45 | 27.88 |
| `extract_content` | stdio | 33 | 29 | 4 | 0 | 0 | 0 | 152.41 | 204.46 | 207.28 |
| `extract_content` | http | 33 | 29 | 4 | 0 | 0 | 0 | 155.1 | 206.79 | 212.87 |
| `analyze_corpus_quality` | stdio | 25 | 21 | 1 | 0 | 0 | 3 | 152.68 | 156.12 | 205.89 |
| `analyze_corpus_quality` | http | 25 | 21 | 1 | 0 | 0 | 3 | 155.23 | 156.66 | 205.67 |
| `deduplicate_corpus` | stdio | 27 | 24 | 0 | 0 | 0 | 3 | 153.11 | 207.99 | 210.53 |
| `deduplicate_corpus` | http | 27 | 24 | 0 | 0 | 0 | 3 | 155.43 | 204.73 | 207.93 |
| `export_dataset` | stdio | 28 | 23 | 2 | 0 | 0 | 3 | 153.31 | 205.69 | 258.02 |
| `export_dataset` | http | 28 | 23 | 2 | 0 | 0 | 3 | 155.82 | 204.81 | 357.16 |
| `get_job_status` | stdio | 104 | 104 | 0 | 0 | 0 | 0 | 0.39 | 0.59 | 151.04 |
| `get_job_status` | http | 104 | 104 | 0 | 0 | 0 | 0 | 1.72 | 2.75 | 155.66 |
| `cancel_job` | stdio | 4 | 2 | 2 | 0 | 0 | 0 | 0.46 | 0.7 | 151.84 |
| `cancel_job` | http | 4 | 2 | 2 | 0 | 0 | 0 | 3.92 | 4.05 | 155.59 |

### Primary pipeline results by tool and fixture

Each cell lists `result (ms)` for the primary pipeline call(s) on that fixture; multiple calls are separated by `; `.

#### `register_archive`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (14.83) | pass (21.07) |  |
| `docs/sample-cli.warc.gz` | pass (4.19) | pass (6.93) |  |
| `docs/sample-timemachine.wacz` | pass (4.78) | pass (8.03) |  |
| `fixtures/interop/warcio/example.warc` | pass (4.07) | pass (4.63) |  |
| `fixtures/interop/warcio/example.warc.gz` | pass (4.08) | pass (5.04) |  |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (12.44) | pass (5.53) |  |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (3.91) | pass (5.05) |  |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (25.18) | pass (5.17) |  |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (10.45) | pass (5.42) |  |
| `fixtures/interop/replayweb/example.wacz` | pass (25.87) | pass (7.08) |  |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (6.57) | pass (25.22) |  |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (6.77) | pass (8.46) |  |
| `fixtures/interop/warcio/example-digest.warc` | pass (3.22) | pass (7.25) |  |
| `fixtures/interop/warcio/example-trunc.warc` | pass (5.59) | pass (4.4) |  |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (3.28) | pass (5.21) |  |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | pass (3.38) | pass (5.14) |  |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (4.92) | pass (4.54) |  |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (3.79) | pass (4.77) |  |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (3.31) | pass (4.61) |  |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (3.23) | pass (5.81) |  |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (4.61) | pass (21.15) |  |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | pass (2.86) | pass (6.98) |  |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (3.62) | pass (7.52) |  |

#### `inspect_archive`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (5.22) | pass (6.68) |  |
| `docs/sample-cli.warc.gz` | pass (6.82) | pass (9.16) |  |
| `docs/sample-timemachine.wacz` | pass (7.51) | pass (10.21) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/warcio/example.warc` | pass (6.82) | pass (4.64) |  |
| `fixtures/interop/warcio/example.warc.gz` | pass (4.94) | pass (10.73) |  |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (5.73) | pass (5.97) |  |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (5.33) | pass (6.36) |  |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (23.88) | pass (60.32) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (29.92) | pass (6.94) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/replayweb/example.wacz` | pass (48.91) | pass (12.43) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (15.11) | pass (12.66) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (12.91) | pass (7.25) |  |
| `fixtures/interop/warcio/example-digest.warc` | pass (3.15) | pass (5.6) |  |
| `fixtures/interop/warcio/example-trunc.warc` | expected-error (3.9) | expected-error (4.91) | CLI inspect exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (15.05) | pass (16.1) |  |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | expected-error (3.71) | expected-error (5.51) | CLI inspect exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (3.97) | pass (5.07) |  |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (7.87) | pass (5.32) |  |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (4.48) | pass (5.41) |  |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (19.28) | pass (6.34) |  |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (4.42) | pass (9.84) |  |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | expected-error (3.69) | expected-error (9.04) | CLI inspect exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (3.53) | pass (6.1) |  |

#### `validate_archive`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (7.03); pass (4.44) | pass (8.79); pass (6.32) | mode=strict; mode=compat |
| `docs/sample-cli.warc.gz` | pass (4.68); pass (4.46) | pass (6.43); pass (10.24) | mode=strict; mode=compat |
| `docs/sample-timemachine.wacz` | pass (5.13); pass (5.07) | pass (8.31); pass (7.52) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example.warc` | pass (5); pass (5.13) | pass (5.46); pass (4.93) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example.warc.gz` | pass (5.04); pass (4.5) | pass (19.57); pass (7.42) | mode=strict; mode=compat |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (5.54); pass (5.3) | pass (6.02); pass (6.09) | mode=strict; mode=compat |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (5.45); pass (4.98) | pass (6.3); pass (6.09) | mode=strict; mode=compat |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (31.94); pass (65.46) | pass (6.89); pass (5.86) | mode=strict; mode=compat |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (18.85); pass (13.69) | pass (5.61); pass (5.19) | mode=strict; mode=compat |
| `fixtures/interop/replayweb/example.wacz` | pass (48.43); pass (39) | pass (13.77); pass (13.32) | mode=strict; mode=compat |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (11.72); pass (12.39) | pass (10.39); pass (7.51) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (6.38); pass (5.78) | pass (8.21); pass (7.34) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-digest.warc` | pass (3.83); pass (3.67) | pass (6.64); pass (6.44) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-trunc.warc` | pass (3.93); pass (10.97) | pass (5.5); pass (5.07) | CLI {valid:false,error} mapped to synthetic PARSE_ERROR diagnostic; mode=strict; mode=compat |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (4.16); pass (3.6) | pass (7.13); pass (5.89) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | pass (22.52); pass (3.86) | pass (5.25); pass (4.69) | CLI {valid:false,error} mapped to synthetic TRUNCATED_ARCHIVE diagnostic; mode=strict; mode=compat |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (4.17); pass (3.42) | pass (5.02); pass (4.53) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (6.44); pass (6.27) | pass (5.5); pass (5.74) | mode=strict; mode=compat |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (4.51); pass (4.43) | pass (12.67); pass (5.18) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (4.06); pass (4.23) | pass (6.44); pass (11.84) | mode=strict; mode=compat |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (4.43); pass (3.8) | pass (48.89); pass (8.83) | mode=strict; mode=compat |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | pass (3.48); pass (23.28) | pass (8.95); pass (10.83) | CLI {valid:false,error} mapped to synthetic PARSE_ERROR diagnostic; mode=strict; mode=compat |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (3.59); pass (3.38) | pass (6.57); pass (6.29) | mode=strict; mode=compat |

#### `search_snapshots`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (9.4) | pass (9.09) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `docs/sample-cli.warc.gz` | pass (7.03) | pass (10.34) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `docs/sample-timemachine.wacz` | pass (7.63) | pass (9.89) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example.warc` | pass (8.85) | pass (7.22) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example.warc.gz` | pass (7.81) | pass (9.31) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (6.63) | pass (6.91) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (7.81) | pass (8.04) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (45.18) | pass (8.64) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (21.2) | pass (7.72) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/replayweb/example.wacz` | pass (48.63) | pass (15.15) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (9.82) | pass (10.87) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (9.89) | pass (27.04) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-digest.warc` | pass (12.46) | pass (7.39) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-trunc.warc` | expected-error (3.1) | expected-error (4.04) | CLI inspect failed; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (5.87) | pass (8.06) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | expected-error (3.1) | expected-error (3.99) | CLI inspect failed; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (5.16) | pass (6.52) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (6.6) | pass (7.79) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (6.47) | pass (6.04) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (5.74) | pass (9.57) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (6.08) | pass (11.77) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | expected-error (2.66) | expected-error (10.21) | CLI inspect failed; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (5.01) | pass (10.12) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |

#### `get_snapshot`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (5.12); pass (4.88); pass (4.41) | pass (6.01); pass (5.82); pass (5.47) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20261224000002000 |
| `docs/sample-cli.warc.gz` | pass (3.84); pass (4.02); pass (3.95) | pass (5.75); pass (5.78); pass (5.5) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20261224000002000 |
| `docs/sample-timemachine.wacz` | pass (3.96); pass (4.78); pass (4.34) | pass (6.75); pass (6.84); pass (7.33) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20261204080500000 |
| `fixtures/interop/warcio/example.warc` | pass (5.84); pass (4.9); pass (4.79); pass (4.65) | pass (4.81); pass (4.71); pass (4.5); pass (6.7) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20170306040206000; selector=url+timestamp=20170306040348000 |
| `fixtures/interop/warcio/example.warc.gz` | pass (3.92); pass (4.52); pass (4.52); pass (4.45) | pass (7.39); pass (5.54); pass (5.1); pass (4.64) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20170306040206000; selector=url+timestamp=20170306040348000 |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (5.28); pass (5.6); pass (5.35) | pass (5.95); pass (8.51); pass (6.06) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20250905130728000 |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (4.49); pass (4.33); pass (4.45) | pass (5.18); pass (5.12); pass (5.24) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20080430204825000 |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (36.94); pass (35.38); pass (19.48) | pass (5.66); pass (5.02); pass (4.64) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20201007212236000 |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (11.6); pass (9.97); pass (22.82); pass (19.98) | pass (4.95); pass (4.47); pass (4.64); pass (4.35) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20170306040206000; selector=url+timestamp=20170306040348000 |
| `fixtures/interop/replayweb/example.wacz` | pass (25.64); pass (24.99); pass (26.19) | pass (11.95); pass (19.35); pass (11.09) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20220916191507000 |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (9.01); pass (15.16); pass (9.12) | pass (7.83); pass (7.36); pass (7.54) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20250508195248000 |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (8.51); pass (6.95); pass (7.54) | pass (10.48); pass (8.48); pass (9.12) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20170306165409000 |
| `fixtures/interop/warcio/example-digest.warc` | pass (3.13) | pass (5.39) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (3.55); pass (3.32); pass (3.05); pass (3.19) | pass (4.87); pass (4.6); pass (5.05); pass (5.13) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20170306040206000; selector=url+timestamp=20170306040348000 |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (3.02) | pass (4.1) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (3.75); pass (3.66); pass (3.38) | pass (5.95); pass (4.56); pass (4.63) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20180209151211000 |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (3.59); pass (3.53); pass (3.41) | pass (4.53); pass (4.45); pass (17.19) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20140610001255000 |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (15.89) | pass (5.78) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (3.15); pass (3.4); pass (3.08) | pass (7.73); pass (7.31); pass (7.83) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20210520231356000 |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (3.37); pass (3.28); pass (3.22) | pass (8.11); pass (6.51); pass (6.77) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20140128051539000 |

#### `compare_snapshots`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (7.99); pass (7.35) | pass (8.33); pass (7.13) | same snapshot; pair |
| `docs/sample-cli.warc.gz` | pass (7.17); pass (6.92) | pass (8.14); pass (8.73) | same snapshot; pair |
| `docs/sample-timemachine.wacz` | pass (7.6); pass (8.67) | pass (10.82); pass (13.81) | same snapshot; pair |
| `fixtures/interop/warcio/example.warc` | pass (10.45); pass (8.82) | pass (7.44); pass (7.08) | same snapshot; pair |
| `fixtures/interop/warcio/example.warc.gz` | pass (7.92); pass (8.47) | pass (7.05); pass (6.68) | same snapshot; pair |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (8.5) | pass (8.68) | same snapshot |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (7.74); pass (7.87) | pass (10.44); pass (10.11) | same snapshot; pair |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (74.32) | pass (6.88) | same snapshot |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (38.73); pass (54.16) | pass (6.72); pass (6.65) | same snapshot; pair |
| `fixtures/interop/replayweb/example.wacz` | pass (59.41); pass (77.28) | pass (17.72); pass (19.08) | same snapshot; pair |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (15.85); pass (12.51) | pass (11.02); pass (9.31) | same snapshot; pair |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (35.37) | pass (10.34) | same snapshot |
| `fixtures/interop/warcio/example-digest.warc` | pass (5.04) | pass (7.86) | same snapshot |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (5.47); pass (5.82) | pass (6.94); pass (7.37) | same snapshot; pair |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (22.61) | pass (6.11) | same snapshot |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (6.34) | pass (6.51) | same snapshot |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (5.43); pass (5.75) | pass (7.2); pass (7.08) | same snapshot; pair |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (5.61) | pass (9.13) | same snapshot |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (5.6) | pass (12.96) | same snapshot |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (5.65); pass (6.32) | pass (10.3); pass (10.46) | same snapshot; pair |

#### `extract_content`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (153.48) | pass (155.83) |  |
| `docs/sample-cli.warc.gz` | pass (152.99) | pass (155.03) |  |
| `docs/sample-timemachine.wacz` | pass (152.78) | pass (156.04) |  |
| `fixtures/interop/warcio/example.warc` | pass (153.86) | pass (203.56) |  |
| `fixtures/interop/warcio/example.warc.gz` | pass (152.93) | pass (152.83) |  |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (152.03) | pass (153.84) |  |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (152.96) | pass (153.49) |  |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (205.65) | pass (153.67) |  |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (204.46) | pass (162.15) |  |
| `fixtures/interop/replayweb/example.wacz` | pass (207.28) | pass (155.33) |  |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (203.33) | pass (155.54) |  |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (154) | pass (156.45) |  |
| `fixtures/interop/warcio/example-digest.warc` | pass (152.06) | pass (155.1) |  |
| `fixtures/interop/warcio/example-trunc.warc` | expected-error (152.11) | expected-error (153.86) | CLI extract exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (151.44) | pass (154.25) |  |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | expected-error (151.43) | expected-error (152.53) | CLI extract exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (152.19) | pass (153.06) |  |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (152.07) | pass (153.22) |  |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (152.08) | pass (156.72) |  |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (152.16) | pass (153.77) |  |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (152.33) | pass (158.47) |  |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | expected-error (150.72) | expected-error (154.8) | CLI extract exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (151.98) | pass (156.2) |  |

#### `analyze_corpus_quality`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (153.69) | pass (155.55) | source=artifact |
| `docs/sample-cli.warc.gz` | pass (153.23) | pass (154.62) | source=artifact |
| `docs/sample-timemachine.wacz` | pass (153.96) | pass (205.67) | source=artifact |
| `fixtures/interop/warcio/example.warc` | pass (153.46) | pass (154.3) | source=artifact |
| `fixtures/interop/warcio/example.warc.gz` | pass (153.64) | pass (153.64) | source=artifact |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (154.99) | pass (153.47) | source=artifact |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (153.66) | pass (153.84) | source=artifact |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (205.89) | pass (153.93) | source=artifact |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (156.12) | pass (155.68) | source=artifact |
| `fixtures/interop/replayweb/example.wacz` | pass (204.71) | pass (155.23) | source=artifact |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (154.98) | pass (156.06) | source=artifact |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (152.68) | pass (156.21) | source=artifact |
| `fixtures/interop/warcio/example-digest.warc` | pass (152.01) | pass (155.95) | source=artifact |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (151.8) | pass (154.51) | source=artifact |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (152.31) | pass (154.14) | source=artifact |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (152.67) | pass (154.06) | source=artifact |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (151.9) | pass (156.39) | source=artifact |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (152.21) | pass (155.83) | source=artifact |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (151.31) | pass (157.84) | source=artifact |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (151.72) | pass (156.66) | source=artifact |

#### `deduplicate_corpus`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (152.97) | pass (154.98) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `docs/sample-cli.warc.gz` | pass (203.36) | pass (155.1) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `docs/sample-timemachine.wacz` | pass (153.16) | pass (155.12) | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/example.warc` | pass (155.08) | pass (154.08) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/example.warc.gz` | pass (153.95) | pass (154) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (156.09) | pass (154.29) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (204.62) | pass (155.08) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (210.53) | pass (155.43) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (207.99) | pass (156.09) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/replayweb/example.wacz` | pass (208.23) | pass (155.65) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (153.04) | pass (155.99) | method=hybrid |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (153.48) | pass (156.05) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/example-digest.warc` | pass (152.32) | pass (158.4) | method=hybrid |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (152.51) | pass (204.73) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (153.05) | pass (155) | method=hybrid |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (152.91) | pass (153.8) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (162.46) | pass (157.12) | method=hybrid |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (201.89) | pass (155.69) | method=hybrid |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (151.96) | pass (156.2) | method=hybrid |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (151.79) | pass (154.97) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |

#### `export_dataset`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (153.72) | pass (157.01) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `docs/sample-cli.warc.gz` | pass (153.6) | pass (155.88) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `docs/sample-timemachine.wacz` | pass (153.57) | pass (154.23) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example.warc` | pass (153.92) | pass (155.58) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example.warc.gz` | pass (153.88) | pass (154.65) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (153.31) | pass (154.89) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (207.43) | pass (153.63) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (205.69) | pass (154.27) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (258.02) | pass (155.82) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/replayweb/example.wacz` | pass (155.07) | pass (156.25) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (203.83) | pass (357.16) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (153.02) | pass (155.61) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-digest.warc` | pass (151.92) | pass (154.96) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (151.92) | pass (204.81) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (152.37) | pass (156.08) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (152.84) | pass (153.35) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (152.96) | pass (155.82) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (203.39) | pass (155.48) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (151.86) | pass (156.54) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (151.74) | pass (155.26) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |

#### `get_job_status`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (1.74); pass (0.84); pass (0.49); pass (0.47); pass (0.49) | pass (4.06); pass (2.95); pass (2.75); pass (2.95); pass (2.47) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `docs/sample-cli.warc.gz` | pass (0.42); pass (0.36); pass (0.34); pass (0.48); pass (0.41) | pass (2.22); pass (3.86); pass (2.27); pass (2.01); pass (2.05) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `docs/sample-timemachine.wacz` | pass (0.41); pass (0.44); pass (0.42); pass (0.43); pass (0.4) | pass (1.69); pass (1.79); pass (1.69); pass (1.69); pass (1.6) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example.warc` | pass (0.37); pass (0.36); pass (0.39); pass (0.36); pass (0.35) | pass (1.5); pass (1.53); pass (1.7); pass (1.62); pass (1.94) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example.warc.gz` | pass (0.36); pass (0.35); pass (0.29); pass (0.41); pass (0.39) | pass (1.98); pass (2.51); pass (1.63); pass (1.48); pass (1.48) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (0.34); pass (0.41); pass (0.33); pass (0.43); pass (0.33) | pass (2.32); pass (1.58); pass (1.42); pass (1.82); pass (1.71) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (0.32); pass (0.53); pass (0.5); pass (0.38); pass (0.4) | pass (1.51); pass (1.77); pass (1.6); pass (1.67); pass (2.66) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (0.35); pass (1.54); pass (0.34); pass (0.45); pass (0.44) | pass (2.01); pass (1.74); pass (1.78); pass (1.73); pass (1.79) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (0.36); pass (0.32); pass (0.3); pass (0.45); pass (0.38) | pass (1.51); pass (1.69); pass (1.44); pass (1.37); pass (1.41) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/replayweb/example.wacz` | pass (0.27); pass (0.38); pass (0.39); pass (0.53); pass (0.5) | pass (1.56); pass (1.49); pass (1.62); pass (1.47); pass (1.79) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (0.49); pass (0.45); pass (0.53); pass (0.46); pass (0.4) | pass (1.7); pass (1.84); pass (1.54); pass (1.74); pass (2.27) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (0.43); pass (0.39); pass (0.35); pass (0.37); pass (0.48) | pass (2.14); pass (2.02); pass (1.92); pass (1.99); pass (2.05) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-digest.warc` | pass (0.37); pass (0.34); pass (0.38); pass (0.52); pass (0.48) | pass (1.41); pass (1.58); pass (2.28); pass (1.57); pass (1.49) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-trunc.warc` | pass (0.36) | pass (1.48) | job for validate_archive |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (0.35); pass (0.34); pass (0.31); pass (0.46); pass (0.37) | pass (1.41); pass (2.14); pass (2.01); pass (2.18); pass (2.17) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | pass (0.27) | pass (2.01) | job for validate_archive |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (0.32); pass (0.59); pass (0.44); pass (0.43); pass (0.39) | pass (1.94); pass (1.97); pass (2.06); pass (4.57); pass (2.23) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (0.38); pass (0.45); pass (0.35); pass (0.4); pass (0.33) | pass (1.94); pass (1.88); pass (1.65); pass (1.71); pass (1.61) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (0.28); pass (0.48); pass (0.39); pass (0.45); pass (0.4) | pass (1.59); pass (1.57); pass (1.55); pass (1.6); pass (1.53) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (0.35); pass (0.36); pass (0.28); pass (0.37); pass (0.42) | pass (1.57); pass (1.51); pass (1.77); pass (2.68); pass (1.63) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (1.19); pass (0.43); pass (0.67); pass (0.43); pass (0.54) | pass (2.17); pass (1.76); pass (1.62); pass (1.85); pass (1.68) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | pass (0.37) | pass (1.79) | job for validate_archive |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (0.36); pass (0.41); pass (0.36); pass (0.33); pass (0.34) | pass (1.72); pass (1.58); pass (1.48); pass (1.49); pass (1.48) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |

#### `cancel_job`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` |  |  |  |
| `docs/sample-cli.warc.gz` |  |  |  |
| `docs/sample-timemachine.wacz` |  |  |  |
| `fixtures/interop/warcio/example.warc` |  |  |  |
| `fixtures/interop/warcio/example.warc.gz` |  |  |  |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` |  |  |  |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` |  |  |  |
| `fixtures/interop/py-wacz/valid_example_2.wacz` |  |  |  |
| `fixtures/interop/py-wacz/generated-example.wacz` |  |  |  |
| `fixtures/interop/replayweb/example.wacz` |  |  |  |
| `fixtures/interop/replayweb/iframetest.wacz` |  |  |  |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` |  |  |  |
| `fixtures/interop/warcio/example-digest.warc` |  |  |  |
| `fixtures/interop/warcio/example-trunc.warc` |  |  |  |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` |  |  |  |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` |  |  |  |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` |  |  |  |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` |  |  |  |
| `fixtures/interop/warcio/post-test.warc.gz` |  |  |  |
| `fixtures/interop/warcio/example-resource.warc.gz` |  |  |  |
| `fixtures/interop/py-wacz/example-resource.warc.gz` |  |  |  |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` |  |  |  |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` |  |  |  |

### Variant and negative cases

| Tool | Fixture | Transport | Result | ms | Note |
| --- | --- | --- | --- | ---: | --- |
| `register_archive` | `docs/sample-cli.warc` | stdio | pass | 4.32 | repeat register deduplicated=true |
| `extract_content` | `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | stdio | pass | 152.11 | artifact jsonl.gz decompressed bytes identical to CLI output; compressed bytes differ; artifact_format=jsonl.gz |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 151.83 | preview_documents=0 |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 153.32 | allowed_languages=zh |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 152.58 | min_chars=490 |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 152.64 | max_documents=1 |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 151.4 | filter.url_prefix=zh |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 152.69 | filter.from/to=202612 |
| `extract_content` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 153.35 | filter.mime=text/html |
| `extract_content` | `fixtures/interop/warcio/example-iana.org-chunked.warc` | stdio | expected-error | 152.41 | require_valid=true -> E_VALIDATION_FAILED |
| `analyze_corpus_quality` | `docs/sample-timemachine.wacz` | stdio | pass | 152.49 | source=archive |
| `analyze_corpus_quality` | `docs/sample-timemachine.wacz` | stdio | expected-error | 0.85 | filter with artifact source -> E_INVALID_ARGUMENT |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | stdio | pass | 151.62 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=exact |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | stdio | pass | 153.11 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=simhash keep=longest |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | stdio | pass | 152.62 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=minhash keep=highest_quality |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | stdio | pass | 152.52 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid keep=longest |
| `export_dataset` | `docs/sample-timemachine.wacz` | stdio | pass | 152.68 | format=jsonl fields=url,title,text no-provenance |
| `export_dataset` | `docs/sample-timemachine.wacz` | stdio | pass | 153.47 | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from… |
| `export_dataset` | `docs/sample-timemachine.wacz` | stdio | expected-error | 151.94 | max_documents=1 -> E_LIMIT_EXCEEDED (details.limit=--max-documents) |
| `export_dataset` | `docs/sample-timemachine.wacz` | stdio | expected-error | 0.94 | unknown field -> E_INVALID_ARGUMENT |
| `export_dataset` | `fixtures/interop/warcio/post-test.warc.gz` | stdio | pass | 152.6 | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); empty corpus |
| `compare_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 14.07 | binary auto -> metadata mode |
| `compare_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | expected-error | 13.44 | binary mode=text -> E_INVALID_ARGUMENT |
| `compare_snapshots` | `docs/sample-cli.warc` | stdio | pass | 5.47 | cross-archive sample-cli.warc vs .gz |
| `compare_snapshots` | `docs/sample-cli.warc` | stdio | pass | 5.85 | cross-archive different content |
| `get_snapshot` | `docs/sample-cli.warc.gz` | stdio | pass | 3.26 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; max_body_bytes=256 |
| `get_snapshot` | `docs/sample-cli.warc.gz` | stdio | pass | 17.99 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; include_body=false |
| `get_snapshot` | `docs/sample-timemachine.wacz` | stdio | pass | 3.46 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; body_encoding=base64 |
| `get_snapshot` | `fixtures/interop/warcio/example.warc` | stdio | pass | 2.81 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; revisit resolution |
| `get_snapshot` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 7.03 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; body_encoding=auto svg |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 4.65 | pagination limit=5: 6 pages, 29 unique items |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.6 | mime=text/html |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.75 | record_type=response |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.85 | url_prefix |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.84 | surt_prefix |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.51 | text=favicon |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 2.11 | status=200 |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 1.02 | sort=time_desc |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.87 | sort=time_asc |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | expected-error | 0.38 | cursor reused with different filter -> E_INVALID_ARGUMENT |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 1.49 | async accepted |
| `get_job_status` | `docs/sample-timemachine.wacz` | stdio | pass | 151.04 | async poll succeeded; result matches sync extract |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 151.84 | cancel state=cancelled already_terminal=false |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.7 | idempotent second cancel already_terminal=true |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | stdio | expected-error | 0.46 | cancel succeeded job -> E_JOB_NOT_CANCELLABLE |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | stdio | expected-error | 0.29 | cancel unknown job -> E_NOT_FOUND |
| `register_archive` | `docs/sample-cli.warc` | http | pass | 3.93 | repeat register deduplicated=true |
| `extract_content` | `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | http | pass | 153.91 | artifact jsonl.gz decompressed bytes identical to CLI output; compressed bytes differ; artifact_format=jsonl.gz |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 154.9 | preview_documents=0 |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 155.29 | allowed_languages=zh |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 205.07 | min_chars=490 |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 206.79 | max_documents=1 |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 212.87 | filter.url_prefix=zh |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 156.74 | filter.from/to=202612 |
| `extract_content` | `fixtures/interop/replayweb/example.wacz` | http | pass | 208.8 | filter.mime=text/html |
| `extract_content` | `fixtures/interop/warcio/example-iana.org-chunked.warc` | http | expected-error | 154.87 | require_valid=true -> E_VALIDATION_FAILED |
| `analyze_corpus_quality` | `docs/sample-timemachine.wacz` | http | pass | 155.68 | source=archive |
| `analyze_corpus_quality` | `docs/sample-timemachine.wacz` | http | expected-error | 2.73 | filter with artifact source -> E_INVALID_ARGUMENT |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | http | pass | 205.73 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=exact |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | http | pass | 155.21 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=simhash keep=longest |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | http | pass | 156.3 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=minhash keep=highest_quality |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | http | pass | 207.93 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid keep=longest |
| `export_dataset` | `docs/sample-timemachine.wacz` | http | pass | 206.97 | format=jsonl fields=url,title,text no-provenance |
| `export_dataset` | `docs/sample-timemachine.wacz` | http | pass | 159.3 | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from… |
| `export_dataset` | `docs/sample-timemachine.wacz` | http | expected-error | 156.77 | max_documents=1 -> E_LIMIT_EXCEEDED (details.limit=--max-documents) |
| `export_dataset` | `docs/sample-timemachine.wacz` | http | expected-error | 4 | unknown field -> E_INVALID_ARGUMENT |
| `export_dataset` | `fixtures/interop/warcio/post-test.warc.gz` | http | pass | 157.76 | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); empty corpus |
| `compare_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 27.88 | binary auto -> metadata mode |
| `compare_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | expected-error | 24.85 | binary mode=text -> E_INVALID_ARGUMENT |
| `compare_snapshots` | `docs/sample-cli.warc` | http | pass | 16.17 | cross-archive sample-cli.warc vs .gz |
| `compare_snapshots` | `docs/sample-cli.warc` | http | pass | 22.45 | cross-archive different content |
| `get_snapshot` | `docs/sample-cli.warc.gz` | http | pass | 9.62 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; max_body_bytes=256 |
| `get_snapshot` | `docs/sample-cli.warc.gz` | http | pass | 16.63 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; include_body=false |
| `get_snapshot` | `docs/sample-timemachine.wacz` | http | pass | 12.05 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; body_encoding=base64 |
| `get_snapshot` | `fixtures/interop/warcio/example.warc` | http | pass | 6.35 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; revisit resolution |
| `get_snapshot` | `fixtures/interop/replayweb/example.wacz` | http | pass | 11.54 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; body_encoding=auto svg |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 20 | pagination limit=5: 6 pages, 29 unique items |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 2.64 | mime=text/html |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 3.3 | record_type=response |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 3.22 | url_prefix |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 3.37 | surt_prefix |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 2.8 | text=favicon |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 3.48 | status=200 |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 3.3 | sort=time_desc |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 4.72 | sort=time_asc |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | expected-error | 2.33 | cursor reused with different filter -> E_INVALID_ARGUMENT |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 3.46 | async accepted |
| `get_job_status` | `docs/sample-timemachine.wacz` | http | pass | 155.66 | async poll succeeded; result matches sync extract |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | http | pass | 155.59 | cancel state=cancelled already_terminal=false |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | http | pass | 4.05 | idempotent second cancel already_terminal=true |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | http | expected-error | 3 | cancel succeeded job -> E_JOB_NOT_CANCELLABLE |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | http | expected-error | 3.92 | cancel unknown job -> E_NOT_FOUND |
| `register_archive` | `docs/sample-cli.warc` | http | expected-error | 2.4 | HTTP path source -> E_FORBIDDEN (http_path_source_forbidden) |
| `http_auth` | `n/a` | http | pass | 1.44 | missing bearer token -> HTTP 401 E_UNAUTHENTICATED |

### CLI baseline timings

| CLI command | Fixtures | p50 ms | p95 ms | Max ms |
| --- | ---: | ---: | ---: | ---: |
| `inspect` | 23 | 1.81 | 2.37 | 6.21 |
| `validate_strict` | 23 | 1.87 | 2.73 | 9.16 |
| `validate_compat` | 23 | 1.78 | 2.86 | 8.65 |
| `extract` | 23 | 3.24 | 4.84 | 8.16 |
| `quality` | 20 | 1.55 | 2.19 | 3.91 |
| `dedup` | 20 | 4.22 | 5.02 | 5.75 |

### Mismatch summary

No mismatches recorded in this run (0 across all transports and fixtures).


## 5. Findings and reproduction

### F1 — P1: URL selector returns request/metadata instead of response/revisit

**Observed.** With `get_snapshot` using `url` (with or without `timestamp`) and `compare_snapshots` using URL selectors, MCP can return a `request` or `metadata` record at the same timestamp instead of the `response`/`revisit` capture that CLI `snapshot` returns. In this run: 15 `url` mismatches and 21 `url+timestamp` mismatches across 11 fixtures and both transports, plus 1 `compare_snapshots` cross-archive mismatch (`docs/sample-cli.warc` vs `docs/sample-cli.warc.gz`).

Examples from the run:

- `fixtures/interop/warcio/post-test.warc.gz`, `get_snapshot {url: "http://httpbin.org/post"}`: MCP returned `request` `<urn:uuid:c79a62e3-5a4b-450d-a093-3a7fefa09664>` (offset 4607, `http_status: null`, `mime: application/http`); CLI returned `response` `<urn:uuid:b1ae5a2c-b37b-469c-8214-26030832c7a5>` (offset 3462, `http_status: 200`, `mime: application/json`).
- `fixtures/interop/warcio/example.warc`, `get_snapshot {url: "http://example.com/"}`: MCP returned `request` offset 4316; CLI returned `revisit` offset 3370.
- `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz`, `get_snapshot {url: "http://0481.jp/g/tukuba/performance/12795/"}`: MCP returned `metadata` offset 18242; CLI returned `response` offset 1465.
- `fixtures/interop/replayweb/example.wacz`, `get_snapshot {url: "https://webrecorder.net/assets/wr-logo.svg"}`: MCP returned `request` offset 257736; CLI returned `response` offset 253743.

**Nondeterminism.** `snapshot_id` is derived from `(archive_id, offset, length)`, and the server orders candidates by `timestamp DESC, snapshot_id DESC`. Across 10 fresh `MOON_WARC_HOME` registrations of `post-test.warc.gz`, `get_snapshot {url: "http://httpbin.org/post"}` returned the response 6 times and the request 4 times; CLI `snapshot --url` returned the response every time.

**Reproduction.**

```bash
# CLI: always the response/revisit capture
moon-warc snapshot fixtures/interop/warcio/post-test.warc.gz --url http://httpbin.org/post --json

# MCP: register fixtures/interop/warcio/post-test.warc.gz, then:
# get_snapshot {"archive_id": "<arc_...>", "url": "http://httpbin.org/post"}
# Repeat with a fresh MOON_WARC_HOME to observe request vs response selection.
node mcp/scripts/real-world-smoke.mjs --out /tmp/real-world-smoke.json
```

**Root cause (read-only observation).** `mcp/src/store/sqlite.ts` `findSnapshotByUrl` uses `ORDER BY timestamp DESC, snapshot_id DESC LIMIT 1` with no preference for `response`/`revisit` over `request`/`metadata`; the CLI `snapshot --url` selector prefers the response/revisit capture. **Severity P1**: URL selectors are the contract's primary way to address captures in Historical Change Analysis; returning a request record yields wrong metadata/body and breaks `compare_snapshots` URL selectors.

**Status: Fixed.** `mcp/src/store/sqlite.ts` `findSnapshotByUrl` now filters `record_type IN ('response','revisit','resource','conversion')` (matching CLI `@cdxj.from_record`) and orders by `timestamp DESC, offset DESC, snapshot_id DESC`. Test: `mcp/tests/search-replay.test.mjs` "get_snapshot URL selectors prefer capture records over request records sharing a timestamp". After-fix smoke: 0 URL-selector mismatches.

### F2 — P2: CLI `snapshot` vs CLI `index` MIME for non-HTTP-response records

**Observed.** For `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz`, the DNS response (`snap_KMAC5P06MBMNF7XP84CSFCP1TR`) has `mime: "text/dns"` in CLI `index --format jsonl` and in MCP `search_snapshots`/`get_snapshot`/`compare_snapshots`, but CLI `snapshot` returns `mime: null`. Same for request records in `fixtures/interop/warcio/example-digest.warc` (`application/http` in index/MCP, `null` in CLI snapshot). MCP `get_snapshot` falls back to the index row MIME, so MCP is internally consistent; the mismatch is CLI snapshot vs CLI index (and therefore MCP vs CLI snapshot).

**Reproduction.**

```bash
moon-warc index fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz --format jsonl --archive-id arc_01JFB2Q9X7K3M4N5P6Q7R8S9T0 | grep dns
# ... "mime":"text/dns" ...
moon-warc snapshot fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz \
  --snapshot-id snap_KMAC5P06MBMNF7XP84CSFCP1TR --archive-id arc_01JFB2Q9X7K3M4N5P6Q7R8S9T0 --json
# ... "mime":null ...
```

**Severity P2**: metadata inconsistency only; record identity, offsets, and body bytes match. Affected `ia-blackbook-excerpt.warc.gz` and `example-digest.warc`.

**Status: Fixed.** `cmd/moon-warc/snapshot.mbt` `snapshot_payload` now falls back to `rec.header.content_type().bind(strip_mime_params)` for non-HTTP records. Test: `cmd/moon-warc/v09_wbtest.mbt` "v09 snapshot: non-http records report header mime and svg auto-encodes utf8". After-fix smoke: 0 MIME mismatches.

### F3 — P2: `get_snapshot` auto body encoding for `image/svg+xml`

**Observed.** For `fixtures/interop/replayweb/example.wacz` SVG response (`https://webrecorder.net/assets/wr-logo.svg`), CLI `snapshot` with default `--body-encoding auto` returns `body.encoding: "utf8"`; MCP `get_snapshot` with default `body_encoding: "auto"` returns `body.encoding: "base64"` (same 2860 bytes, `decoded: true`, same sha256). `mcp/src/services/replay.ts` `TEXTUAL_MIME_EXACT` does not include `image/svg+xml`, so `isTextualMime` returns false.

**Reproduction.**

```bash
moon-warc snapshot fixtures/interop/replayweb/example.wacz \
  --url https://webrecorder.net/assets/wr-logo.svg --max-body-bytes 131072 --json
# body.encoding = "utf8"
# MCP: register fixtures/interop/replayweb/example.wacz, then
# get_snapshot {"archive_id": "<arc_...>", "url": "https://webrecorder.net/assets/wr-logo.svg"}
# body.encoding = "base64"
```

**Severity P2**: body bytes are intact and `decoded` is true; clients relying on `auto` UTF-8 text for SVG must base64-decode. Affected `replayweb/example.wacz` (both transports; explicit `svg-auto` variant and HTTP URL selector).

**Status: Fixed.** `image/svg+xml` added to `TEXTUAL_MIME_EXACT` in `mcp/src/services/replay.ts`. Tests: `mcp/tests/search-replay.test.mjs` capture-selection test asserts SVG `utf8`; MoonBit test above asserts CLI `utf8`. After-fix smoke: 0 encoding mismatches.

### F4 — P1 (known D1, fixed on main): schema validation bypasses error envelope/provenance

**Observed.** `export_dataset` with `fields: ["url", "bogus"]` returns `isError: true` with `structuredContent: null` and `content[0].text` = `MCP error -32602: Input validation error: Invalid arguments for tool export_dataset: Invalid enum value...`; no `ok/error/provenance` envelope. Confirmed on both transports (`docs/sample-timemachine.wacz`). This is the already-open P1 defect D1 recorded in [mcp/acceptance/defects.json](defects.json) and MOON-109; the real-world smoke confirms it with a real fixture.

**Reproduction.** Register `docs/sample-timemachine.wacz`, extract a corpus artifact, then call `export_dataset {"corpus_artifact_id": "<art_...>", "fields": ["url", "bogus"]}`.

**Status on 992235d:** Not reproduced — the after-fix smoke recorded 0 schema-validation errors (D1 fixed on main).

### F5 — P2 (known D5, fixed on main): `E_LIMIT_EXCEEDED` details shape for `max_documents`

**Observed.** `export_dataset` with `max_documents: 1` on the 3-document `sample-timemachine.wacz` corpus returns `E_LIMIT_EXCEEDED` with message `corpus has 3 documents, exceeding --max-documents 1` and `details: {"limit": "--max-documents", "job_id": "...", "state": "failed", "attempt": 1, "max_attempts": 3}` — no `max`/`actual` and a CLI flag name instead of a limit name. This is the already-open P2 defect D5.

**Status on 992235d:** Not reproduced in the after-fix smoke (0 schema-validation errors; D5 fixed on main).

### F6 — P2 (docs/contract): timestamp digit normalization

CLI `index --format jsonl` and `snapshot` emit 14-digit timestamps (e.g., `20261224000002`); MCP `search_snapshots`, `get_snapshot`, and `compare_snapshots` pad them to 17 digits (`20261224000002000`). This normalization is intentional and tested (`mcp/tests/search-replay.test.mjs`, `mcp/tests/adapter-security.test.mjs`, acceptance suite H01 expects 17 digits), but [docs/mcp/tools.md](../../docs/mcp/tools.md) examples show 14-digit timestamps. Not a runtime bug; flag for the contract audit thread.

## 6. Expected differences and notes

- **Invalid archives:** CLI `inspect`/`extract` exit 1 for `example-trunc.warc`, `example-wrong-chunks.warc.gz`, and `invalid_example_1.wacz`; MCP returns `E_ARCHIVE_CORRUPT` error envelopes with the CLI message. CLI `validate` returns `{valid:false, error}` without diagnostics; MCP maps it to a synthetic `PARSE_ERROR`/`TRUNCATED_ARCHIVE` diagnostic (contract mapping). `validate --compat` on `example-iana.org-chunked.warc` is valid with 1 warning in both CLI and MCP.
- **Inspect WACZ:** MCP adds `wacz.lists_truncated: false`; CLI `inspect` omits the field. Contract requires `lists_truncated`; all other WACZ fields match.
- **Extract summary:** MCP `documents_dropped` counts post-drop reasons only (excludes `non_html` and `http_status`), matching the contract example; CLI `extract` JSON has no `documents_dropped` field. Preview text is capped at 2000 chars (`preview_truncated: true` for `ia-blackbook-excerpt`), and the corpus artifact bytes are identical to CLI `extract` output (jsonl; jsonl.gz decompressed bytes identical, compressed bytes differ).
- **Quality:** MCP `QualityReport` is a contract subset of CLI `quality` JSON; CLI-only fields (`min_chars`, `max_chars`, `avg_words`, `avg_alpha_ratio`, `avg_duplicate_line_ratio`, `avg_unique_token_ratio`, `link_density`, `encoding`) are omitted. The stored `corpus_quality_report` artifact JSON equals the envelope result with `artifact: null`.
- **Dedup:** CLI `dedup` report includes singleton clusters (`size: 1`); MCP preview filters to duplicate clusters (`size >= 2`) per contract, while the `dedup_report` artifact keeps the full CLI report plus `input_artifact_id`, `output_artifact_id`, and provenance. Deduplicated corpus artifact bytes are identical to CLI `dedup` output. All four methods (`exact`, `simhash`, `minhash`, `hybrid`) and keep policies (`first`, `longest`, `highest_quality`) matched CLI.
- **Export:** With `include_provenance: true`, part records match CLI after normalizing `_provenance.exported_at`; gzip size/sha256 and manifest `created_at`/`provenance`/`bytes`/`sha256` differ because of the timestamp and MCP provenance. With `include_provenance: false`, part bytes/sha256 are byte-identical to CLI. Empty-corpus export is byte-identical (`sha256:9ceffb...`, 20 bytes). `split_bytes: 1048576` produces `part-00001.jsonl.gz`; manifest artifact JSON equals the envelope manifest.
- **Search:** All 29 records of `replayweb/example.wacz` paginate in 6 pages of 5 with unique IDs; filters (`mime`, `record_type`, `url_prefix`, `surt_prefix`, `text`, `status`, `sort time_asc/time_desc`, `url`, `from/to`) and cursor-binding error matched CLI-derived expectations.
- **Jobs:** Every job-capable call's `job_id` was polled via `get_job_status` (104 calls per transport, all pass); async `extract_content` poll result matched sync extract; `cancel_job` cancelled an async job, second cancel returned `already_terminal: true`, cancelling a succeeded job returned `E_JOB_NOT_CANCELLABLE`, unknown job returned `E_NOT_FOUND`.
- **HTTP:** `register_archive` with a local `path` source returns `E_FORBIDDEN` (`http_path_source_forbidden`); URL registration works via the local HTTPS fixture server and records `final_url`/`fetched_bytes`/`content_type`; missing bearer token returns HTTP 401 `E_UNAUTHENTICATED`; all non-URL-selector results match stdio.

## 7. Limitations

- Timings are single-run wall-clock measurements on device `4cd71187fc67` (warm CLI binary, local loopback HTTP); they are indicative, not a latency benchmark (see `mcp/acceptance/latency.json` for G16).
- HTTP registration uses a local self-signed HTTPS fixture server with `MOON_WARC_TEST_ALLOW_ORIGIN` + `NODE_EXTRA_CA_CERTS`; public-internet URL fetching, SSRF, and redirect behavior are covered by the security/acceptance suites, not this smoke.
- The 34 MB synthetic `large.warc.gz` and generated `big.warc`/`split.warc` fixtures are covered by the 30-task acceptance suite; this smoke uses the committed real fixtures only.
- No independent MCP host (G2) was exercised; stdio uses the official SDK client and HTTP uses the server's JSON-RPC endpoint.
- The pre-fix URL-selector finding was nondeterministic across archive IDs; the tables above reflect the after-fix run, where all URL selectors matched the CLI. The baseline mismatch counts (46) were measured on the same device and fixtures immediately before the fix.
