# MCP v0.9 Real-World Smoke Report

- Date: 2026-12-25 (UTC)
- Repository: `XinOrigin/moon-warc`, main `a1f2b25` (includes PR #83/#90) + F1/F2/F3 fix branch
- CLI: `moon-warc 0.9.0` (`_build/native/release/build/cmd/moon-warc/moon-warc.exe`)
- Runtime: Node `v24.24.0`, `linux`, device `4cd71187fc67`
- Transports: stdio and Streamable HTTP (`--transport http`, bearer auth, local HTTPS fixture server for URL registration)
- Fixtures: 23 real repository fixtures (`docs/sample-cli.warc`, `docs/sample-cli.warc.gz`, `docs/sample-timemachine.wacz`, and `fixtures/interop/*`)
- Script: [mcp/scripts/real-world-smoke.mjs](../scripts/real-world-smoke.mjs)
- Run window (after fix, post-merge): `2026-12-25T12:38:00.222Z` → `2026-12-25T12:38:54.218Z`
- Baseline run window (same environment, before fix): `2026-12-25T12:24:04.104Z` → `2026-12-25T12:24:45.629Z`

## 1. Verdict

All 12 MCP tools are registered and callable over both stdio and Streamable HTTP on the real fixtures. After the F1/F2/F3 fixes the smoke recorded **906 cases**: **841 pass**, **35 expected errors**, **0 mismatches**, **0 schema-validation errors**, **30 skipped** (invalid archives with no index/corpus), **0 crashes**, and **0 unexpected errors** (before the fixes on `992235d`, same device: 795 pass, 35 expected errors, 46 mismatches — 17 URL-selector, 19 URL+timestamp-selector, 6 CLI-snapshot-vs-index MIME, 4 SVG body encoding). Every fixture and tool cross-check now matches the CLI. Findings:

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
| `register_archive` | stdio | 24 | 24 | 0 | 0 | 0 | 0 | 7.01 | 14.73 | 17.05 |
| `register_archive` | http | 25 | 24 | 1 | 0 | 0 | 0 | 6.84 | 19.84 | 85.15 |
| `inspect_archive` | stdio | 23 | 20 | 3 | 0 | 0 | 0 | 27.5 | 70.86 | 137.53 |
| `inspect_archive` | http | 23 | 20 | 3 | 0 | 0 | 0 | 12.12 | 47.73 | 63.51 |
| `validate_archive` | stdio | 46 | 46 | 0 | 0 | 0 | 0 | 17.37 | 52.26 | 129.99 |
| `validate_archive` | http | 46 | 46 | 0 | 0 | 0 | 0 | 9.05 | 48.84 | 106.32 |
| `search_snapshots` | stdio | 33 | 29 | 4 | 0 | 0 | 0 | 14.77 | 44.14 | 54.16 |
| `search_snapshots` | http | 33 | 29 | 4 | 0 | 0 | 0 | 10.29 | 43.34 | 72.63 |
| `get_snapshot` | stdio | 66 | 63 | 0 | 0 | 0 | 3 | 12.22 | 56.01 | 80.51 |
| `get_snapshot` | http | 66 | 63 | 0 | 0 | 0 | 3 | 9.38 | 44.43 | 65.17 |
| `compare_snapshots` | stdio | 39 | 35 | 1 | 0 | 0 | 3 | 32.82 | 116.44 | 160.12 |
| `compare_snapshots` | http | 39 | 35 | 1 | 0 | 0 | 3 | 15.88 | 81.88 | 91.83 |
| `extract_content` | stdio | 33 | 29 | 4 | 0 | 0 | 0 | 154.25 | 208.71 | 238.94 |
| `extract_content` | http | 33 | 29 | 4 | 0 | 0 | 0 | 155.46 | 217.28 | 221.09 |
| `analyze_corpus_quality` | stdio | 25 | 21 | 1 | 0 | 0 | 3 | 156.85 | 213.23 | 217.67 |
| `analyze_corpus_quality` | http | 25 | 21 | 1 | 0 | 0 | 3 | 157.33 | 209.29 | 213.24 |
| `deduplicate_corpus` | stdio | 27 | 24 | 0 | 0 | 0 | 3 | 204.64 | 210.93 | 253.91 |
| `deduplicate_corpus` | http | 27 | 24 | 0 | 0 | 0 | 3 | 157.45 | 210.18 | 298.24 |
| `export_dataset` | stdio | 28 | 23 | 2 | 0 | 0 | 3 | 204.74 | 207.08 | 208.87 |
| `export_dataset` | http | 28 | 23 | 2 | 0 | 0 | 3 | 156.66 | 214.28 | 221.06 |
| `get_job_status` | stdio | 104 | 104 | 0 | 0 | 0 | 0 | 0.48 | 0.81 | 152.69 |
| `get_job_status` | http | 104 | 104 | 0 | 0 | 0 | 0 | 1.55 | 2.79 | 153.28 |
| `cancel_job` | stdio | 4 | 2 | 2 | 0 | 0 | 0 | 0.74 | 1.19 | 153.13 |
| `cancel_job` | http | 4 | 2 | 2 | 0 | 0 | 0 | 2.2 | 4.64 | 154.66 |

### Primary pipeline results by tool and fixture

Each cell lists `result (ms)` for the primary pipeline call(s) on that fixture; multiple calls are separated by `; `.

#### `register_archive`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (17.05) | pass (85.15) |  |
| `docs/sample-cli.warc.gz` | pass (7.75) | pass (9.52) |  |
| `docs/sample-timemachine.wacz` | pass (11.71) | pass (12.79) |  |
| `fixtures/interop/warcio/example.warc` | pass (7.01) | pass (11.44) |  |
| `fixtures/interop/warcio/example.warc.gz` | pass (6.73) | pass (7.81) |  |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (5.73) | pass (16.16) |  |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (7.67) | pass (8.53) |  |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (6.53) | pass (12.36) |  |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (10.4) | pass (6.7) |  |
| `fixtures/interop/replayweb/example.wacz` | pass (10.36) | pass (9.84) |  |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (7.38) | pass (19.84) |  |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (5.6) | pass (7.74) |  |
| `fixtures/interop/warcio/example-digest.warc` | pass (17) | pass (6.84) |  |
| `fixtures/interop/warcio/example-trunc.warc` | pass (10.17) | pass (5.37) |  |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (10.57) | pass (6.13) |  |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | pass (5.18) | pass (5.34) |  |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (4.89) | pass (5.79) |  |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (5.62) | pass (4.67) |  |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (6.38) | pass (5.92) |  |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (8.28) | pass (5.68) |  |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (14.73) | pass (20.26) |  |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | pass (5.09) | pass (6.34) |  |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (4.06) | pass (5.88) |  |

#### `inspect_archive`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (11.17) | pass (39.09) |  |
| `docs/sample-cli.warc.gz` | pass (7.82) | pass (30.45) |  |
| `docs/sample-timemachine.wacz` | pass (44.73) | pass (17.74) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/warcio/example.warc` | pass (7.6) | pass (47.73) |  |
| `fixtures/interop/warcio/example.warc.gz` | pass (31.6) | pass (63.51) |  |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (46.44) | pass (35.93) |  |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (47.25) | pass (31.54) |  |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (22.99) | pass (50.01) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (34.56) | pass (14.38) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/replayweb/example.wacz` | pass (110.45) | pass (26.26) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (137.53) | pass (12.13) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (70.86) | pass (12.12) |  |
| `fixtures/interop/warcio/example-digest.warc` | pass (27.5) | pass (7.91) |  |
| `fixtures/interop/warcio/example-trunc.warc` | expected-error (31.97) | expected-error (6.57) | CLI inspect exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (32.72) | pass (7.07) |  |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | expected-error (26.22) | expected-error (6.45) | CLI inspect exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (9.34) | pass (6.1) |  |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (45.7) | pass (5.59) |  |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (9.97) | pass (7.11) |  |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (24.35) | pass (6.3) |  |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (7.3) | pass (10.25) |  |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | expected-error (9.49) | expected-error (8.17) | CLI inspect exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (6.84) | pass (6.52) |  |

#### `validate_archive`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (11.05); pass (12.06) | pass (18.25); pass (21.3) | mode=strict; mode=compat |
| `docs/sample-cli.warc.gz` | pass (5.16); pass (5.38) | pass (31.17); pass (38.1) | mode=strict; mode=compat |
| `docs/sample-timemachine.wacz` | pass (47.83); pass (28.94) | pass (9.05); pass (9.76) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example.warc` | pass (8.23); pass (38.79) | pass (37.02); pass (54.58) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example.warc.gz` | pass (12.36); pass (30.22) | pass (106.32); pass (38.71) | mode=strict; mode=compat |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (40.14); pass (26.44) | pass (34.51); pass (53.57) | mode=strict; mode=compat |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (37.51); pass (35.24) | pass (35.66); pass (10.88) | mode=strict; mode=compat |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (23.29); pass (13.5) | pass (48.84); pass (37.64) | mode=strict; mode=compat |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (15.33); pass (10.34) | pass (9.23); pass (11.98) | mode=strict; mode=compat |
| `fixtures/interop/replayweb/example.wacz` | pass (129.99); pass (39.2) | pass (29.17); pass (16.92) | mode=strict; mode=compat |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (108.43); pass (26.02) | pass (8.68); pass (7.04) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (30.4); pass (39.03) | pass (7.65); pass (10.95) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-digest.warc` | pass (31.26); pass (17.29) | pass (8.85); pass (9.06) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-trunc.warc` | pass (19.46); pass (15.23) | pass (7.03); pass (6.2) | CLI {valid:false,error} mapped to synthetic PARSE_ERROR diagnostic; mode=strict; mode=compat |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (52.26); pass (36.63) | pass (6.84); pass (6.3) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | pass (11.99); pass (38.91) | pass (6.3); pass (5.71) | CLI {valid:false,error} mapped to synthetic TRUNCATED_ARCHIVE diagnostic; mode=strict; mode=compat |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (17.37); pass (7.57) | pass (5.68); pass (5.07) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (13.26); pass (20.37) | pass (5.94); pass (5.95) | mode=strict; mode=compat |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (14.43); pass (82.1) | pass (6.97); pass (7.15) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (15.68); pass (10.22) | pass (5.97); pass (19.38) | mode=strict; mode=compat |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (8.16); pass (5.99) | pass (9.25); pass (7.64) | mode=strict; mode=compat |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | pass (7.32); pass (23.89) | pass (5.77); pass (5.27) | CLI {valid:false,error} mapped to synthetic PARSE_ERROR diagnostic; mode=strict; mode=compat |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (6.39); pass (5.5) | pass (6.23); pass (5.67) | mode=strict; mode=compat |

#### `search_snapshots`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (19.12) | pass (26.1) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `docs/sample-cli.warc.gz` | pass (11.44) | pass (72.63) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `docs/sample-timemachine.wacz` | pass (39.89) | pass (13.57) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example.warc` | pass (16.61) | pass (51.87) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example.warc.gz` | pass (54.16) | pass (36.57) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (29.35) | pass (14.1) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (33.83) | pass (43.34) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (28.52) | pass (39.93) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (14.77) | pass (21.15) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/replayweb/example.wacz` | pass (30.17) | pass (32.02) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (21.68) | pass (11.06) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (46.87) | pass (11.95) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-digest.warc` | pass (44.14) | pass (13.49) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-trunc.warc` | expected-error (6.61) | expected-error (5.24) | CLI inspect failed; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (40.93) | pass (10.01) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | expected-error (11.23) | expected-error (5.2) | CLI inspect failed; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (16.21) | pass (6.59) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (42.2) | pass (7.9) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (24.85) | pass (8.68) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (31.79) | pass (10.33) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (13.96) | pass (10.29) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | expected-error (5.01) | expected-error (5.09) | CLI inspect failed; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (7.84) | pass (20.57) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |

#### `get_snapshot`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (16.37); pass (8.84); pass (9.56) | pass (17.76); pass (12.1); pass (22.56) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20261224000002000 |
| `docs/sample-cli.warc.gz` | pass (7.53); pass (4.68); pass (4.64) | pass (22.46); pass (17.75); pass (49.37) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20261224000002000 |
| `docs/sample-timemachine.wacz` | pass (32.11); pass (10.13); pass (13.18) | pass (23.36); pass (12.47); pass (9.38) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20261204080500000 |
| `fixtures/interop/warcio/example.warc` | pass (9.29); pass (5.87); pass (6.24); pass (12.22) | pass (25.87); pass (12.88); pass (29.44); pass (10.22) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20170306040206000; selector=url+timestamp=20170306040348000 |
| `fixtures/interop/warcio/example.warc.gz` | pass (27.32); pass (33.97); pass (7.97); pass (7.09) | pass (27.51); pass (24.01); pass (40.64); pass (65.17) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20170306040206000; selector=url+timestamp=20170306040348000 |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (18.96); pass (56.01); pass (11.46) | pass (35.11); pass (21.35); pass (30.87) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20250905130728000 |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (11.35); pass (36.19); pass (16.42) | pass (41.14); pass (44.43); pass (28.97) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20080430204825000 |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (8.36); pass (19.8); pass (80.51) | pass (51.92); pass (48.94); pass (38.98) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20201007212236000 |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (8.36); pass (21.1); pass (19.33); pass (22.68) | pass (12.03); pass (6.91); pass (6.97); pass (10.32) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20170306040206000; selector=url+timestamp=20170306040348000 |
| `fixtures/interop/replayweb/example.wacz` | pass (53.81); pass (66.91); pass (50.4) | pass (12.37); pass (25.84); pass (16.97) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20220916191507000 |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (41.69); pass (53.74); pass (62.58) | pass (8.62); pass (9.2); pass (9) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20250508195248000 |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (22.93); pass (8.95); pass (34.73) | pass (6.78); pass (6.7); pass (6.68) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20170306165409000 |
| `fixtures/interop/warcio/example-digest.warc` | pass (28.6) | pass (7.29) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (9.22); pass (35.72); pass (13.85); pass (11.09) | pass (6.88); pass (7.04); pass (6.57); pass (6.87) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20170306040206000; selector=url+timestamp=20170306040348000 |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (9.44) | pass (4.5) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (43.36); pass (25.2); pass (18.47) | pass (5.34); pass (6.15); pass (6.24) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20180209151211000 |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (49.68); pass (40.99); pass (74.76) | pass (6.4); pass (6.44); pass (6.38) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20140610001255000 |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (7.04) | pass (8.48) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (10.15); pass (7.37); pass (12.13) | pass (13.1); pass (9.02); pass (8.36) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20210520231356000 |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (5.32); pass (4.42); pass (4.37) | pass (6.93); pass (6.08); pass (7.37) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; selector=url; selector=url+timestamp=20140128051539000 |

#### `compare_snapshots`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (21.18); pass (11.27) | pass (59.05); pass (86.19) | same snapshot; pair |
| `docs/sample-cli.warc.gz` | pass (7.52); pass (7.53) | pass (25.84); pass (21.05) | same snapshot; pair |
| `docs/sample-timemachine.wacz` | pass (58.04); pass (47.76) | pass (20.1); pass (17.11) | same snapshot; pair |
| `fixtures/interop/warcio/example.warc` | pass (11.83); pass (52.07) | pass (35.86); pass (41.47) | same snapshot; pair |
| `fixtures/interop/warcio/example.warc.gz` | pass (33.28); pass (19.79) | pass (81.88); pass (91.83) | same snapshot; pair |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (27.55) | pass (22.95) | same snapshot |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (13.93); pass (76.55) | pass (61.13); pass (44.66) | same snapshot; pair |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (31.35) | pass (35.33) | same snapshot |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (96.63); pass (116.44) | pass (16.46); pass (13.49) | same snapshot; pair |
| `fixtures/interop/replayweb/example.wacz` | pass (150.56); pass (36.87) | pass (31.67); pass (40.69) | same snapshot; pair |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (160.12); pass (46.31) | pass (13.72); pass (12.62) | same snapshot; pair |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (22.87) | pass (9.47) | same snapshot |
| `fixtures/interop/warcio/example-digest.warc` | pass (63.44) | pass (10.44) | same snapshot |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (36.56); pass (27.78) | pass (10.33); pass (9.98) | same snapshot; pair |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (63.87) | pass (6.83) | same snapshot |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (81.23) | pass (9.14) | same snapshot |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (40.44); pass (77.01) | pass (9.54); pass (9.29) | same snapshot; pair |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (32.82) | pass (7.99) | same snapshot |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (18.38) | pass (13.76) | same snapshot |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (20.46); pass (8.13) | pass (10.85); pass (8.88) | same snapshot; pair |

#### `extract_content`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (158.7) | pass (163.79) |  |
| `docs/sample-cli.warc.gz` | pass (153.95) | pass (205.71) |  |
| `docs/sample-timemachine.wacz` | pass (154.28) | pass (161.51) |  |
| `fixtures/interop/warcio/example.warc` | pass (204.52) | pass (221.09) |  |
| `fixtures/interop/warcio/example.warc.gz` | pass (206.2) | pass (156.89) |  |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (204.24) | pass (207.18) |  |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (204.07) | pass (206.29) |  |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (203.74) | pass (219.18) |  |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (238.94) | pass (217.28) |  |
| `fixtures/interop/replayweb/example.wacz` | pass (211.63) | pass (156.64) |  |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (154.09) | pass (159.59) |  |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (203.94) | pass (156.18) |  |
| `fixtures/interop/warcio/example-digest.warc` | pass (154.12) | pass (155.46) |  |
| `fixtures/interop/warcio/example-trunc.warc` | expected-error (203.52) | expected-error (154.26) | CLI extract exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (153.78) | pass (156.83) |  |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | expected-error (159.04) | expected-error (153.9) | CLI extract exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (204.06) | pass (156.8) |  |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (205.24) | pass (153.2) |  |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (208.71) | pass (154.4) |  |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (157.19) | pass (155.04) |  |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (153.68) | pass (156.1) |  |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | expected-error (153.48) | expected-error (154.81) | CLI extract exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (153.35) | pass (155.16) |  |

#### `analyze_corpus_quality`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (156.85) | pass (160.48) | source=artifact |
| `docs/sample-cli.warc.gz` | pass (155.09) | pass (209.49) | source=artifact |
| `docs/sample-timemachine.wacz` | pass (155.18) | pass (160.08) | source=artifact |
| `fixtures/interop/warcio/example.warc` | pass (154.04) | pass (208.52) | source=artifact |
| `fixtures/interop/warcio/example.warc.gz` | pass (160.19) | pass (207.7) | source=artifact |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (155.92) | pass (213.24) | source=artifact |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (155.43) | pass (156.07) | source=artifact |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (206) | pass (209.29) | source=artifact |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (206.24) | pass (158.1) | source=artifact |
| `fixtures/interop/replayweb/example.wacz` | pass (213.23) | pass (157.23) | source=artifact |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (214.63) | pass (158.65) | source=artifact |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (155.4) | pass (157.03) | source=artifact |
| `fixtures/interop/warcio/example-digest.warc` | pass (209.75) | pass (157.33) | source=artifact |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (204.99) | pass (156.17) | source=artifact |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (203.32) | pass (155.06) | source=artifact |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (157.47) | pass (155.76) | source=artifact |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (217.67) | pass (154.39) | source=artifact |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (153.95) | pass (167.73) | source=artifact |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (154.43) | pass (157.81) | source=artifact |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (153.63) | pass (157.22) | source=artifact |

#### `deduplicate_corpus`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (155.21) | pass (160.27) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `docs/sample-cli.warc.gz` | pass (155.14) | pass (190.77) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `docs/sample-timemachine.wacz` | pass (209.77) | pass (208.34) | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/example.warc` | pass (205.24) | pass (210.18) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/example.warc.gz` | pass (206.81) | pass (298.24) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (207.63) | pass (208.63) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (204.83) | pass (206.35) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (206.27) | pass (206.66) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (205.69) | pass (157.3) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/replayweb/example.wacz` | pass (253.91) | pass (205.91) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (154.07) | pass (157.51) | method=hybrid |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (210.93) | pass (155.75) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/example-digest.warc` | pass (204.13) | pass (156.05) | method=hybrid |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (205.17) | pass (155.73) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (204.33) | pass (154.51) | method=hybrid |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (203.82) | pass (205.28) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (212.66) | pass (154.77) | method=hybrid |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (204.64) | pass (153.97) | method=hybrid |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (154.24) | pass (156.77) | method=hybrid |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (153.38) | pass (157.45) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |

#### `export_dataset`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (205.78) | pass (221.06) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `docs/sample-cli.warc.gz` | pass (206.64) | pass (167.97) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `docs/sample-timemachine.wacz` | pass (206.68) | pass (207.44) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example.warc` | pass (204.29) | pass (216.16) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example.warc.gz` | pass (205.69) | pass (207.38) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (208.87) | pass (159.7) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (207.35) | pass (214.28) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (204.72) | pass (159.52) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (204.74) | pass (157.78) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/replayweb/example.wacz` | pass (207.08) | pass (207) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (207) | pass (156.1) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (205) | pass (156) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-digest.warc` | pass (204.6) | pass (156.66) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (205.47) | pass (155.01) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (206.09) | pass (154.58) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (204.99) | pass (155.54) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (204.64) | pass (157.25) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (204.61) | pass (154.11) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (204.31) | pass (156.23) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (153.38) | pass (157.16) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |

#### `get_job_status`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (1.93); pass (0.77); pass (0.55); pass (0.51); pass (0.46) | pass (3.77); pass (2.45); pass (2.12); pass (1.91); pass (1.97) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `docs/sample-cli.warc.gz` | pass (0.42); pass (0.46); pass (0.49); pass (0.53); pass (0.74) | pass (4.56); pass (2.48); pass (2.4); pass (4.84); pass (2.02) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `docs/sample-timemachine.wacz` | pass (0.5); pass (0.52); pass (0.41); pass (0.46); pass (0.39) | pass (1.57); pass (1.61); pass (1.53); pass (1.52); pass (1.58) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example.warc` | pass (0.39); pass (0.32); pass (0.34); pass (0.46); pass (0.63) | pass (1.48); pass (1.64); pass (1.64); pass (1.5); pass (1.48) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example.warc.gz` | pass (0.42); pass (0.33); pass (0.37); pass (0.41); pass (0.42) | pass (1.44); pass (2.49); pass (1.84); pass (1.47); pass (1.56) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (0.34); pass (0.36); pass (0.41); pass (0.45); pass (0.4) | pass (1.64); pass (1.72); pass (1.76); pass (1.95); pass (1.63) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (0.4); pass (0.47); pass (0.41); pass (0.42); pass (0.36) | pass (1.73); pass (1.57); pass (1.39); pass (1.47); pass (1.48) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (1.89); pass (0.46); pass (0.39); pass (0.47); pass (0.39) | pass (1.27); pass (1.43); pass (1.41); pass (1.46); pass (2.15) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (0.31); pass (0.41); pass (0.38); pass (0.47); pass (0.46) | pass (1.43); pass (1.44); pass (1.36); pass (1.42); pass (1.43) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/replayweb/example.wacz` | pass (0.32); pass (0.39); pass (0.32); pass (0.52); pass (0.72) | pass (1.49); pass (1.43); pass (1.54); pass (1.72); pass (1.74) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (0.59); pass (0.55); pass (0.57); pass (0.76); pass (0.59) | pass (1.56); pass (1.55); pass (1.66); pass (1.49); pass (1.63) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (0.55); pass (0.52); pass (0.48); pass (0.57); pass (0.56) | pass (1.48); pass (1.55); pass (1.48); pass (1.73); pass (1.49) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-digest.warc` | pass (0.51); pass (0.51); pass (0.57); pass (0.58); pass (0.66) | pass (1.43); pass (2.7); pass (1.8); pass (1.79); pass (1.69) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-trunc.warc` | pass (0.81) | pass (1.55) | job for validate_archive |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (0.65); pass (0.71); pass (0.8); pass (0.74); pass (0.64) | pass (1.41); pass (2.79); pass (1.48); pass (1.43); pass (1.36) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | pass (0.51) | pass (1.47) | job for validate_archive |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (0.48); pass (0.7); pass (0.63); pass (0.6); pass (0.56) | pass (1.48); pass (1.35); pass (1.36); pass (1.33); pass (1.39) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (0.47); pass (0.69); pass (0.94); pass (0.71); pass (0.68) | pass (1.32); pass (1.34); pass (1.54); pass (1.44); pass (1.35) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (0.6); pass (0.66); pass (0.62); pass (0.85); pass (0.52) | pass (1.4); pass (1.31); pass (1.35); pass (1.47); pass (1.46) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (0.41); pass (0.42); pass (0.41); pass (0.43); pass (1.57) | pass (1.38); pass (1.76); pass (1.77); pass (1.46); pass (1.61) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (0.66); pass (0.46); pass (0.41); pass (0.41); pass (0.62) | pass (1.79); pass (1.81); pass (14.68); pass (3.99); pass (2.6) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | pass (0.4) | pass (2.31) | job for validate_archive |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (0.49); pass (0.43); pass (0.34); pass (0.43); pass (0.38) | pass (2.1); pass (1.8); pass (1.67); pass (1.87); pass (2.36) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |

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
| `register_archive` | `docs/sample-cli.warc` | stdio | pass | 3.53 | repeat register deduplicated=true |
| `extract_content` | `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | stdio | pass | 152.69 | artifact jsonl.gz decompressed bytes identical to CLI output; compressed bytes differ; artifact_format=jsonl.gz |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 152.5 | preview_documents=0 |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 154.11 | allowed_languages=zh |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 152.45 | min_chars=490 |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 153.13 | max_documents=1 |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 153.88 | filter.url_prefix=zh |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 153.88 | filter.from/to=202612 |
| `extract_content` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 154.25 | filter.mime=text/html |
| `extract_content` | `fixtures/interop/warcio/example-iana.org-chunked.warc` | stdio | expected-error | 153.8 | require_valid=true -> E_VALIDATION_FAILED |
| `analyze_corpus_quality` | `docs/sample-timemachine.wacz` | stdio | pass | 204.63 | source=archive |
| `analyze_corpus_quality` | `docs/sample-timemachine.wacz` | stdio | expected-error | 0.98 | filter with artifact source -> E_INVALID_ARGUMENT |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | stdio | pass | 153.63 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=exact |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | stdio | pass | 153.6 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=simhash keep=longest |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | stdio | pass | 208.12 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=minhash keep=highest_quality |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | stdio | pass | 203.72 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid keep=longest |
| `export_dataset` | `docs/sample-timemachine.wacz` | stdio | pass | 204.55 | format=jsonl fields=url,title,text no-provenance |
| `export_dataset` | `docs/sample-timemachine.wacz` | stdio | pass | 154.46 | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from… |
| `export_dataset` | `docs/sample-timemachine.wacz` | stdio | expected-error | 153.6 | max_documents=1 -> E_LIMIT_EXCEEDED (details.limit=MAX_EXPORT_DOCUMENTS) |
| `export_dataset` | `docs/sample-timemachine.wacz` | stdio | expected-error | 1.44 | unknown field -> E_INVALID_ARGUMENT |
| `export_dataset` | `fixtures/interop/warcio/post-test.warc.gz` | stdio | pass | 153.44 | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); empty corpus |
| `compare_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 17.14 | binary auto -> metadata mode |
| `compare_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | expected-error | 17.87 | binary mode=text -> E_INVALID_ARGUMENT |
| `compare_snapshots` | `docs/sample-cli.warc` | stdio | pass | 14.89 | cross-archive sample-cli.warc vs .gz |
| `compare_snapshots` | `docs/sample-cli.warc` | stdio | pass | 34.39 | cross-archive different content |
| `get_snapshot` | `docs/sample-cli.warc.gz` | stdio | pass | 5.24 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; max_body_bytes=256 |
| `get_snapshot` | `docs/sample-cli.warc.gz` | stdio | pass | 5.45 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; include_body=false |
| `get_snapshot` | `docs/sample-timemachine.wacz` | stdio | pass | 5.11 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; body_encoding=base64 |
| `get_snapshot` | `fixtures/interop/warcio/example.warc` | stdio | pass | 4.61 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; revisit resolution |
| `get_snapshot` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 9.85 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; body_encoding=auto svg |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 12.31 | pagination limit=5: 6 pages, 29 unique items |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 1.09 | mime=text/html |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 1.54 | record_type=response |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 1.79 | url_prefix |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 2.21 | surt_prefix |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 12.9 | text=favicon |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 2.12 | status=200 |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 2.22 | sort=time_desc |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 1.64 | sort=time_asc |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | expected-error | 0.7 | cursor reused with different filter -> E_INVALID_ARGUMENT |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 2.09 | async accepted |
| `get_job_status` | `docs/sample-timemachine.wacz` | stdio | pass | 152.69 | async poll succeeded; result matches sync extract |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 153.13 | cancel state=cancelled already_terminal=false |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 1.19 | idempotent second cancel already_terminal=true |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | stdio | expected-error | 0.74 | cancel succeeded job -> E_JOB_NOT_CANCELLABLE |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | stdio | expected-error | 0.47 | cancel unknown job -> E_NOT_FOUND |
| `register_archive` | `docs/sample-cli.warc` | http | pass | 4.31 | repeat register deduplicated=true |
| `extract_content` | `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | http | pass | 154.75 | artifact jsonl.gz decompressed bytes identical to CLI output; compressed bytes differ; artifact_format=jsonl.gz |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 154.88 | preview_documents=0 |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 154.3 | allowed_languages=zh |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 153.24 | min_chars=490 |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 154.45 | max_documents=1 |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 154.33 | filter.url_prefix=zh |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 154.64 | filter.from/to=202612 |
| `extract_content` | `fixtures/interop/replayweb/example.wacz` | http | pass | 155.95 | filter.mime=text/html |
| `extract_content` | `fixtures/interop/warcio/example-iana.org-chunked.warc` | http | expected-error | 153.93 | require_valid=true -> E_VALIDATION_FAILED |
| `analyze_corpus_quality` | `docs/sample-timemachine.wacz` | http | pass | 153.44 | source=archive |
| `analyze_corpus_quality` | `docs/sample-timemachine.wacz` | http | expected-error | 4.78 | filter with artifact source -> E_INVALID_ARGUMENT |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | http | pass | 154.82 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=exact |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | http | pass | 154.81 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=simhash keep=longest |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | http | pass | 154.37 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=minhash keep=highest_quality |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | http | pass | 213.61 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid keep=longest |
| `export_dataset` | `docs/sample-timemachine.wacz` | http | pass | 154.27 | format=jsonl fields=url,title,text no-provenance |
| `export_dataset` | `docs/sample-timemachine.wacz` | http | pass | 154.32 | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from… |
| `export_dataset` | `docs/sample-timemachine.wacz` | http | expected-error | 153.66 | max_documents=1 -> E_LIMIT_EXCEEDED (details.limit=MAX_EXPORT_DOCUMENTS) |
| `export_dataset` | `docs/sample-timemachine.wacz` | http | expected-error | 3.16 | unknown field -> E_INVALID_ARGUMENT |
| `export_dataset` | `fixtures/interop/warcio/post-test.warc.gz` | http | pass | 154.4 | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); empty corpus |
| `compare_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 15.88 | binary auto -> metadata mode |
| `compare_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | expected-error | 17.22 | binary mode=text -> E_INVALID_ARGUMENT |
| `compare_snapshots` | `docs/sample-cli.warc` | http | pass | 7.69 | cross-archive sample-cli.warc vs .gz |
| `compare_snapshots` | `docs/sample-cli.warc` | http | pass | 7.12 | cross-archive different content |
| `get_snapshot` | `docs/sample-cli.warc.gz` | http | pass | 4.77 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; max_body_bytes=256 |
| `get_snapshot` | `docs/sample-cli.warc.gz` | http | pass | 4.4 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; include_body=false |
| `get_snapshot` | `docs/sample-timemachine.wacz` | http | pass | 4.5 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; body_encoding=base64 |
| `get_snapshot` | `fixtures/interop/warcio/example.warc` | http | pass | 4.24 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; revisit resolution |
| `get_snapshot` | `fixtures/interop/replayweb/example.wacz` | http | pass | 8.29 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; body_encoding=auto svg |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 10.52 | pagination limit=5: 6 pages, 29 unique items |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 1.43 | mime=text/html |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 1.8 | record_type=response |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 2.08 | url_prefix |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 1.81 | surt_prefix |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 2.01 | text=favicon |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 1.98 | status=200 |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 2.28 | sort=time_desc |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 2.18 | sort=time_asc |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | expected-error | 1.27 | cursor reused with different filter -> E_INVALID_ARGUMENT |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 2.51 | async accepted |
| `get_job_status` | `docs/sample-timemachine.wacz` | http | pass | 153.28 | async poll succeeded; result matches sync extract |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | http | pass | 154.66 | cancel state=cancelled already_terminal=false |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | http | pass | 4.64 | idempotent second cancel already_terminal=true |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | http | expected-error | 2.2 | cancel succeeded job -> E_JOB_NOT_CANCELLABLE |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | http | expected-error | 1.69 | cancel unknown job -> E_NOT_FOUND |
| `register_archive` | `docs/sample-cli.warc` | http | expected-error | 1.84 | HTTP path source -> E_FORBIDDEN (http_path_source_forbidden) |
| `http_auth` | `n/a` | http | pass | 1.01 | missing bearer token -> HTTP 401 E_UNAUTHENTICATED |

### CLI baseline timings

| CLI command | Fixtures | p50 ms | p95 ms | Max ms |
| --- | ---: | ---: | ---: | ---: |
| `inspect` | 23 | 3.68 | 7.09 | 8.2 |
| `validate_strict` | 23 | 3.05 | 8.68 | 11.46 |
| `validate_compat` | 23 | 4.09 | 13.12 | 15.82 |
| `extract` | 23 | 4.86 | 16.36 | 19.61 |
| `quality` | 20 | 2.66 | 4.79 | 7.34 |
| `dedup` | 20 | 7.23 | 16.57 | 24.42 |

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

## 8. Mismatch classification

Added as a docs-only follow-up to the report above (no `mcp/src/` or CLI changes). Re-ran the smoke on current `main` (`992235d`). The F1/F2/F3 causes classified below are fixed in PR #92 (D-057/D-058/D-059); this section preserves the historical per-case classification of the pre-fix run:

```bash
moon build cmd/moon-warc --target native --release
cd mcp && npm ci && npm run build
cd ..
node mcp/scripts/real-world-smoke.mjs --out /tmp/rws.json
```

Re-run result: **906 cases — 790 pass, 35 expected errors, 51 mismatches, 0 schema-validation errors, 0 unexpected errors, 30 skipped**. The 2 schema-validation errors from the report are gone because PR #82 (D1) is on main; the 51 vs 47 mismatch count is F1's nondeterministic `snapshot_id` tie-break (23 `url+timestamp` + 17 `url` cases on this run vs 21 + 15 in the report).

### 8.1 Classification of the 47 mismatches and 2 schema-validation errors (report run)

| Finding | Kind | Cases | Tool | Classification | Severity | Root cause | Disposition on main (`992235d`) |
| --- | --- | ---: | --- | --- | --- | --- | --- |
| F1 | `get_snapshot` URL+timestamp selector returns `request`/`metadata` instead of `response`/`revisit` | 21 | MCP `get_snapshot` | Product bug (MCP) | P1 | `mcp/src/store/sqlite.ts:673`: `findSnapshotByUrl` uses `ORDER BY timestamp DESC, snapshot_id DESC LIMIT 1` over all snapshot rows; `snapshot_id` is a hash of `(archive_id, offset, length)`, so the tie-break among same-timestamp records is effectively random. CLI `select_snapshot_record` (`cmd/moon-warc/snapshot.mbt:186`) scores candidates via `@cdxj.from_record`, which only emits `response`/`resource`/`revisit`/`conversion` records (`cdxj/cdxj.mbt:104-108`); a `request`/`metadata` row is never a URL candidate. | Open on main; covered by F1 fix thread (snapshot selection). Re-run: 23 cases. |
| F1 | `get_snapshot` URL selector returns `request`/`metadata` | 15 | MCP `get_snapshot` | Product bug (MCP) | P1 | Same as above (`mcp/src/store/sqlite.ts:673`). | Open on main; covered by F1 fix thread. Re-run: 17 cases. |
| F1 | `compare_snapshots` URL selector selects `request` instead of `response` | 1 | MCP `compare_snapshots` | Product bug (MCP) | P1 | Same `resolveSnapshot` -> `findSnapshotByUrl` path (`mcp/src/services/replay.ts:409`, `mcp/src/store/sqlite.ts:673`). | Open on main; covered by F1 fix thread. Re-run: 1 case (`docs/sample-cli.warc`, HTTP). |
| F2 | `get_snapshot` MIME (`cli-snapshot-index-mime`) | 2 | MCP vs CLI `snapshot` | Product bug (CLI metadata inconsistency) | P2 | `cmd/moon-warc/snapshot.mbt:437-441`: `snapshot_payload` only sets `mime` for resource/conversion records or a successfully parsed HTTP payload; DNS `response` and non-HTTP `request` records fall through to `None`. CLI `index` emits the WARC Content-Type; MCP `mapCliSnapshot` (`mcp/src/services/replay.ts:117`) falls back to the index row, so MCP is internally consistent. | Open on main; covered by F2 fix thread (mime). Re-run: 2 cases (`example-digest.warc`, stdio+http). |
| F2 | `compare_snapshots` MIME (`cli-snapshot-index-mime`) | 4 | MCP vs CLI `snapshot` | Product bug (CLI metadata inconsistency) | P2 | Same as above (`cmd/moon-warc/snapshot.mbt:437`), surfaced through `compare_snapshots` summaries. | Open on main; covered by F2 fix thread. Re-run: 4 cases (`ia-blackbook-excerpt.warc.gz`, `example-digest.warc`, both transports). |
| F3 | `get_snapshot` SVG auto body encoding (`image/svg+xml` returned as `base64` instead of `utf8`) | 4 | MCP `get_snapshot` | Product bug (MCP) | P2 | `mcp/src/services/replay.ts:44-59`: `TEXTUAL_MIME_EXACT` omits `image/svg+xml`, and `isTextualMime` only accepts `text/*` plus that set. CLI `is_text_mime` (`cmd/moon-warc/replay.mbt:251-256`) treats any MIME containing `xml` as text. Body bytes are identical; only `body.encoding` differs. | Open on main; covered by F3 fix thread (svg encoding). Re-run: 4 cases (`replayweb/example.wacz`). |
| F4 (D1) | `export_dataset` schema validation (2 schema-validation errors, not mismatches) | 2 | MCP `export_dataset` | Product bug (MCP) | P1 | SDK Zod validation rejected `fields: ["url", "bogus"]` before the handler, returning bare `MCP error -32602` with no `structuredContent`/provenance. | **Fixed on main by #82** (commit `9375b81`; `mcp/src/tools/registry.ts:952-959` wraps schema failures in the `E_INVALID_ARGUMENT` envelope). Re-run: 0 schema errors; both transports record `expected-error` `E_INVALID_ARGUMENT`. |

Totals: 37 F1 + 6 F2 + 4 F3 = **47 mismatches**, plus 2 F4 schema-validation errors. No report mismatch is classified as expected behavior; all 49 are product bugs: 39 MCP P1 (37 F1 + 2 F4, the latter fixed by #82), 4 MCP P2 (F3), and 6 CLI P2 (F2). The only behavior in the report that is intentionally different from the CLI and not counted as a mismatch is the 17-digit timestamp padding (F6 in section 5).

### 8.2 Related defect not counted in the 47

| Finding | Kind | Cases | Tool | Classification | Severity | Root cause | Disposition on main (`992235d`) |
| --- | --- | ---: | --- | --- | --- | --- | --- |
| F5 (D5) | `export_dataset` `max_documents=1` reports `details.limit: "--max-documents"` with no `max`/`actual` (recorded as expected-error) | 2 | MCP `export_dataset` | Product bug (MCP) | P2 | `mcp/src/adapter/cli.ts:274-279` builds `details.limit` from the regex capture (`--max-documents`) and never parses `max`/`actual`. | Open on main; fix is in open PR #83 (commit `2af193a` adds `limitDetailsFromMessage`, mapping it to `limit: "MAX_EXPORT_DOCUMENTS", max, actual`). |

### 8.3 Per-case classification (current-main re-run)

Every mismatch from the `992235d` re-run (`/tmp/rws.json`, 51 cases), classified against the same root causes. Selector values are the variant label from the mismatch detail (`url` or `url+timestamp=<ts>` for `get_snapshot`/`compare_snapshots`, `snapshot_id`, `svg-auto`).

| # | Tool | Transport | Fixture | Selector/variant | Finding (kind) | Classification | Severity | Root cause |
| ---: | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | get_snapshot | stdio | fixtures/interop/warcio/example.warc | url+timestamp=20170306040206000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 2 | get_snapshot | stdio | fixtures/interop/warcio/example.warc.gz | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 3 | get_snapshot | stdio | fixtures/interop/warcio/example.warc.gz | url+timestamp=20170306040348000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 4 | get_snapshot | stdio | fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 5 | get_snapshot | stdio | fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz | url+timestamp=20250905130728000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 6 | get_snapshot | stdio | fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 7 | get_snapshot | stdio | fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz | url+timestamp=20080430204825000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 8 | compare_snapshots | stdio | fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz | url | F2 (cli-snapshot-index-mime) | Product bug (CLI) | P2 | cmd/moon-warc/snapshot.mbt:437 |
| 9 | get_snapshot | stdio | fixtures/interop/py-wacz/valid_example_2.wacz | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 10 | get_snapshot | stdio | fixtures/interop/py-wacz/valid_example_2.wacz | url+timestamp=20201007212236000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 11 | get_snapshot | stdio | fixtures/interop/py-wacz/generated-example.wacz | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 12 | get_snapshot | stdio | fixtures/interop/py-wacz/generated-example.wacz | url+timestamp=20170306040206000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 13 | get_snapshot | stdio | fixtures/interop/py-wacz/generated-example.wacz | url+timestamp=20170306040348000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 14 | get_snapshot | stdio | fixtures/interop/replayweb/example.wacz | url | F3 (cli-snapshot-body-encoding) | Product bug (MCP) | P2 | mcp/src/services/replay.ts:44 |
| 15 | get_snapshot | stdio | fixtures/interop/replayweb/example.wacz | url+timestamp=20220916191507000 | F3 (cli-snapshot-body-encoding) | Product bug (MCP) | P2 | mcp/src/services/replay.ts:44 |
| 16 | get_snapshot | stdio | fixtures/interop/warcio/example-iana.org-chunked.warc | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 17 | get_snapshot | stdio | fixtures/interop/warcio/example-iana.org-chunked.warc | url+timestamp=20170306165409000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 18 | get_snapshot | stdio | fixtures/interop/warcio/example-digest.warc | snapshot_id | F2 (cli-snapshot-index-mime) | Product bug (CLI) | P2 | cmd/moon-warc/snapshot.mbt:437 |
| 19 | compare_snapshots | stdio | fixtures/interop/warcio/example-digest.warc | url | F2 (cli-snapshot-index-mime) | Product bug (CLI) | P2 | cmd/moon-warc/snapshot.mbt:437 |
| 20 | get_snapshot | stdio | fixtures/interop/warcio/example-bad-non-chunked.warc.gz | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 21 | get_snapshot | stdio | fixtures/interop/warcio/example-bad-non-chunked.warc.gz | url+timestamp=20170306040206000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 22 | get_snapshot | stdio | fixtures/interop/warcio/example-bad-non-chunked.warc.gz | url+timestamp=20170306040348000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 23 | get_snapshot | stdio | fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 24 | get_snapshot | stdio | fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz | url+timestamp=20180209151211000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 25 | get_snapshot | stdio | fixtures/interop/replayweb/example.wacz | svg-auto | F3 (cli-snapshot-body-encoding) | Product bug (MCP) | P2 | mcp/src/services/replay.ts:44 |
| 26 | get_snapshot | http | fixtures/interop/warcio/example.warc | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 27 | get_snapshot | http | fixtures/interop/warcio/example.warc | url+timestamp=20170306040206000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 28 | get_snapshot | http | fixtures/interop/warcio/example.warc | url+timestamp=20170306040348000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 29 | get_snapshot | http | fixtures/interop/warcio/example.warc.gz | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 30 | get_snapshot | http | fixtures/interop/warcio/example.warc.gz | url+timestamp=20170306040348000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 31 | get_snapshot | http | fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 32 | get_snapshot | http | fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz | url+timestamp=20080430204825000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 33 | compare_snapshots | http | fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz | url | F2 (cli-snapshot-index-mime) | Product bug (CLI) | P2 | cmd/moon-warc/snapshot.mbt:437 |
| 34 | get_snapshot | http | fixtures/interop/py-wacz/generated-example.wacz | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 35 | get_snapshot | http | fixtures/interop/py-wacz/generated-example.wacz | url+timestamp=20170306040206000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 36 | get_snapshot | http | fixtures/interop/py-wacz/generated-example.wacz | url+timestamp=20170306040348000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 37 | get_snapshot | http | fixtures/interop/replayweb/example.wacz | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 38 | get_snapshot | http | fixtures/interop/replayweb/example.wacz | url+timestamp=20220916191507000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 39 | get_snapshot | http | fixtures/interop/replayweb/iframetest.wacz | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 40 | get_snapshot | http | fixtures/interop/replayweb/iframetest.wacz | url+timestamp=20250508195248000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 41 | get_snapshot | http | fixtures/interop/warcio/example-iana.org-chunked.warc | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 42 | get_snapshot | http | fixtures/interop/warcio/example-iana.org-chunked.warc | url+timestamp=20170306165409000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 43 | get_snapshot | http | fixtures/interop/warcio/example-digest.warc | snapshot_id | F2 (cli-snapshot-index-mime) | Product bug (CLI) | P2 | cmd/moon-warc/snapshot.mbt:437 |
| 44 | compare_snapshots | http | fixtures/interop/warcio/example-digest.warc | url | F2 (cli-snapshot-index-mime) | Product bug (CLI) | P2 | cmd/moon-warc/snapshot.mbt:437 |
| 45 | get_snapshot | http | fixtures/interop/warcio/example-bad-non-chunked.warc.gz | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 46 | get_snapshot | http | fixtures/interop/warcio/example-bad-non-chunked.warc.gz | url+timestamp=20170306040206000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 47 | get_snapshot | http | fixtures/interop/warcio/example-bad-non-chunked.warc.gz | url+timestamp=20170306040348000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 48 | get_snapshot | http | fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 49 | get_snapshot | http | fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz | url+timestamp=20180209151211000 | F1 (url-timestamp-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 50 | compare_snapshots | http | docs/sample-cli.warc | url | F1 (url-selector-record-mismatch) | Product bug (MCP) | P1 | mcp/src/store/sqlite.ts:673 |
| 51 | get_snapshot | http | fixtures/interop/replayweb/example.wacz | svg-auto | F3 (cli-snapshot-body-encoding) | Product bug (MCP) | P2 | mcp/src/services/replay.ts:44 |

Current-main counts by finding: F1 = 41 (23 `get_snapshot` `url+timestamp`, 17 `get_snapshot` `url`, 1 `compare_snapshots` `url`), F2 = 6 (rows 8, 18, 19, 33, 43, 44), F3 = 4 (rows 14, 15, 25, 51); total 51.

Three notes for the fix threads:
- Row 14/15/25/51 (F3): on the report run these were 4 cases on `replayweb/example.wacz`; the selector variant mix shifts between runs as F1 changes which record a URL selector picks.
- Rows 18/43 and 19/44 (F2): MCP `get_snapshot`/`compare_snapshots` return `application/http` / `text/dns` (index row fallback at `mcp/src/services/replay.ts:117`) while CLI `snapshot` returns `mime: null`.
- Rows 37/38 (F1) and 14/15/25/51 (F3) overlap on `replayweb/example.wacz`; a fix for F1 alone still leaves the SVG F3 mismatch, and vice versa.
