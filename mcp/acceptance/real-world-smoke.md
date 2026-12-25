# MCP v0.9 Real-World Smoke Report

- Date: 2026-12-25 (UTC)
- Repository: `XinOrigin/moon-warc`, commit `1a3662e0eabff6dae6636d357fb851e45d9875f7`
- CLI: `moon-warc 0.9.0` (`_build/native/release/build/cmd/moon-warc/moon-warc.exe`)
- Runtime: Node `v24.24.0`, `linux`, device `4cd71187fc67`
- Transports: stdio and Streamable HTTP (`--transport http`, bearer auth, local HTTPS fixture server for URL registration)
- Fixtures: 23 real repository fixtures (`docs/sample-cli.warc`, `docs/sample-cli.warc.gz`, `docs/sample-timemachine.wacz`, and `fixtures/interop/*`)
- Script: [mcp/scripts/real-world-smoke.mjs](../scripts/real-world-smoke.mjs)
- Run window: `2026-12-25T11:17:56.414Z` → `2026-12-25T11:18:34.485Z`

## 1. Verdict

All 12 MCP tools are registered and callable over both stdio and Streamable HTTP on the real fixtures. The smoke recorded **906 cases** (primary pipeline + variants + negative cases): **794 pass**, **33 expected errors**, **47 mismatches**, **2 schema-validation errors**, **30 skipped** (invalid archives with no index/corpus), **0 crashes**, and **0 unexpected errors**. Every valid fixture's `inspect`, `validate` (strict + compat), `search`, `extract`, `quality`, `dedup`, and `export` output matched the CLI cross-check; the mismatches are concentrated in three findings:

| ID | Severity | Area | Summary |
| --- | --- | --- | --- |
| F1 | **P1** | `get_snapshot` / `compare_snapshots` URL selectors | URL selector can return a `request` or `metadata` record instead of the `response`/`revisit` capture when records share a timestamp; CLI `snapshot` consistently returns the response/revisit. Nondeterministic across archive IDs. |
| F2 | P2 | CLI `snapshot` vs CLI `index` MIME | For non-HTTP-response records (DNS response, request records), CLI `snapshot` reports `mime: null` while CLI `index` and MCP `search`/`get_snapshot`/`compare` report the WARC Content-Type (`text/dns`, `application/http`). |
| F3 | P2 | `get_snapshot` auto body encoding | For `image/svg+xml`, CLI `snapshot` auto-encodes `utf8`; MCP `get_snapshot` auto-encodes `base64` (`TEXTUAL_MIME_EXACT` lacks `image/svg+xml`). Body bytes are identical. |
| F4 | **P1** (known D1) | Schema validation envelope | Unknown `export_dataset` field is rejected by SDK schema validation as bare `MCP error -32602` with no `structuredContent`/provenance (open defect D1 from MOON-109). |
| F5 | P2 (known D5) | `E_LIMIT_EXCEEDED` details | `export_dataset` `max_documents` limit reports `details.limit: "--max-documents"` without `max`/`actual` (open defect D5). |

No defects were fixed in this PR (out of scope); `mcp/src/` is untouched.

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
| `register_archive` | stdio | 24 | 24 | 0 | 0 | 0 | 0 | 4.26 | 6.82 | 16.12 |
| `register_archive` | http | 25 | 24 | 1 | 0 | 0 | 0 | 5.64 | 19.92 | 21.56 |
| `inspect_archive` | stdio | 23 | 20 | 3 | 0 | 0 | 0 | 4.17 | 5.43 | 21.29 |
| `inspect_archive` | http | 23 | 20 | 3 | 0 | 0 | 0 | 6.05 | 8.77 | 28.72 |
| `validate_archive` | stdio | 46 | 46 | 0 | 0 | 0 | 0 | 4.58 | 13.19 | 30.33 |
| `validate_archive` | http | 46 | 46 | 0 | 0 | 0 | 0 | 6.41 | 11.24 | 16.05 |
| `search_snapshots` | stdio | 33 | 29 | 4 | 0 | 0 | 0 | 5.85 | 9.15 | 14.44 |
| `search_snapshots` | http | 33 | 29 | 4 | 0 | 0 | 0 | 7.35 | 12.1 | 13.24 |
| `get_snapshot` | stdio | 66 | 42 | 0 | 21 | 0 | 3 | 3.91 | 8.65 | 26.57 |
| `get_snapshot` | http | 66 | 42 | 0 | 21 | 0 | 3 | 5.15 | 9.31 | 31.86 |
| `compare_snapshots` | stdio | 39 | 33 | 1 | 2 | 0 | 3 | 6.51 | 16.94 | 26.19 |
| `compare_snapshots` | http | 39 | 32 | 1 | 3 | 0 | 3 | 8.31 | 15.7 | 16.89 |
| `extract_content` | stdio | 33 | 29 | 4 | 0 | 0 | 0 | 152.62 | 154.04 | 154.76 |
| `extract_content` | http | 33 | 29 | 4 | 0 | 0 | 0 | 154.72 | 156.86 | 204.46 |
| `analyze_corpus_quality` | stdio | 25 | 21 | 1 | 0 | 0 | 3 | 152.93 | 153.48 | 153.74 |
| `analyze_corpus_quality` | http | 25 | 21 | 1 | 0 | 0 | 3 | 155.11 | 157 | 227.83 |
| `deduplicate_corpus` | stdio | 27 | 24 | 0 | 0 | 0 | 3 | 153.19 | 154.78 | 202.93 |
| `deduplicate_corpus` | http | 27 | 24 | 0 | 0 | 0 | 3 | 154.75 | 156.53 | 206.57 |
| `export_dataset` | stdio | 28 | 23 | 1 | 0 | 1 | 3 | 152.85 | 154.22 | 212.93 |
| `export_dataset` | http | 28 | 23 | 1 | 0 | 1 | 3 | 154.87 | 156.33 | 157.22 |
| `get_job_status` | stdio | 104 | 104 | 0 | 0 | 0 | 0 | 0.54 | 0.79 | 152.15 |
| `get_job_status` | http | 104 | 104 | 0 | 0 | 0 | 0 | 1.56 | 2.73 | 153.68 |
| `cancel_job` | stdio | 4 | 2 | 2 | 0 | 0 | 0 | 0.48 | 0.76 | 152.53 |
| `cancel_job` | http | 4 | 2 | 2 | 0 | 0 | 0 | 1.82 | 4.26 | 154.56 |

### Primary pipeline results by tool and fixture

Each cell lists `result (ms)` for the primary pipeline call(s) on that fixture; multiple calls are separated by `; `.

#### `register_archive`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (16.12) | pass (19.92) |  |
| `docs/sample-cli.warc.gz` | pass (4.64) | pass (6.46) |  |
| `docs/sample-timemachine.wacz` | pass (7.25) | pass (5.9) |  |
| `fixtures/interop/warcio/example.warc` | pass (4.08) | pass (5.43) |  |
| `fixtures/interop/warcio/example.warc.gz` | pass (5.13) | pass (6.82) |  |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (4.06) | pass (5.05) |  |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (4.01) | pass (6.11) |  |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (4.56) | pass (5.25) |  |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (5.27) | pass (5.25) |  |
| `fixtures/interop/replayweb/example.wacz` | pass (6.82) | pass (6.35) |  |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (3.66) | pass (20.49) |  |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (5.33) | pass (6.89) |  |
| `fixtures/interop/warcio/example-digest.warc` | pass (4.07) | pass (6) |  |
| `fixtures/interop/warcio/example-trunc.warc` | pass (3.79) | pass (5.07) |  |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (3.82) | pass (4.9) |  |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | pass (3.67) | pass (5.17) |  |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (5.17) | pass (4.87) |  |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (3.97) | pass (4.84) |  |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (4.42) | pass (4.93) |  |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (4.26) | pass (5.64) |  |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (4.62) | pass (21.56) |  |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | pass (3.87) | pass (6.43) |  |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (4.26) | pass (6.07) |  |

#### `inspect_archive`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (5.43) | pass (6.51) |  |
| `docs/sample-cli.warc.gz` | pass (5.32) | pass (6.05) |  |
| `docs/sample-timemachine.wacz` | pass (5.36) | pass (6.14) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/warcio/example.warc` | pass (3.88) | pass (5.06) |  |
| `fixtures/interop/warcio/example.warc.gz` | pass (4.5) | pass (5.22) |  |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (4.17) | pass (5.58) |  |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (4.4) | pass (6.5) |  |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (21.29) | pass (5.69) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (5) | pass (5.76) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/replayweb/example.wacz` | pass (9.03) | pass (8.77) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (4.19) | pass (8.38) | MCP adds wacz.lists_truncated (CLI inspect omits it) |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (3.8) | pass (6.17) |  |
| `fixtures/interop/warcio/example-digest.warc` | pass (3.83) | pass (5.89) |  |
| `fixtures/interop/warcio/example-trunc.warc` | expected-error (3.71) | expected-error (5.44) | CLI inspect exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (3.62) | pass (4.91) |  |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | expected-error (4.7) | expected-error (5.45) | CLI inspect exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (3.98) | pass (13.53) |  |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (4.9) | pass (5.26) |  |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (4.15) | pass (5.02) |  |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (3.59) | pass (6.08) |  |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (3.55) | pass (7.32) |  |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | expected-error (3.45) | expected-error (28.72) | CLI inspect exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (3.68) | pass (7.9) |  |

#### `validate_archive`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (6.67); pass (5.22) | pass (8.69); pass (6.66) | mode=strict; mode=compat |
| `docs/sample-cli.warc.gz` | pass (4.58); pass (30.33) | pass (6.76); pass (6.26) | mode=strict; mode=compat |
| `docs/sample-timemachine.wacz` | pass (5.28); pass (5.09) | pass (6.66); pass (6.54) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example.warc` | pass (4.08); pass (4.08) | pass (5.78); pass (5.16) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example.warc.gz` | pass (27.25); pass (5.18) | pass (16.05); pass (6.12) | mode=strict; mode=compat |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (4.43); pass (4.03) | pass (6.09); pass (5.44) | mode=strict; mode=compat |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (23.13); pass (4.67) | pass (7.07); pass (7.03) | mode=strict; mode=compat |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (4.63); pass (4.81) | pass (5.72); pass (5.21) | mode=strict; mode=compat |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (5.41); pass (5.13) | pass (7.74); pass (6.86) | mode=strict; mode=compat |
| `fixtures/interop/replayweb/example.wacz` | pass (12.62); pass (13.19) | pass (11.54); pass (11.24) | mode=strict; mode=compat |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (4.7); pass (4.38) | pass (10.58); pass (8.15) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (5.38); pass (4.21) | pass (6.92); pass (6.63) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-digest.warc` | pass (4.29); pass (4.21) | pass (7.8); pass (7.01) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-trunc.warc` | pass (3.75); pass (12.23) | pass (5.86); pass (5.18) | CLI {valid:false,error} mapped to synthetic PARSE_ERROR diagnostic; mode=strict; mode=compat |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (4.08); pass (3.66) | pass (5.54); pass (4.93) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | pass (4.43); pass (4.34) | pass (6.36); pass (5.75) | CLI {valid:false,error} mapped to synthetic TRUNCATED_ARCHIVE diagnostic; mode=strict; CLI {valid:false,error} mapped to synthetic TRUNCATED_ARCHIVE diagnostic… |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (4.44); pass (4.25) | pass (5.44); pass (4.85) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (5.49); pass (4.62) | pass (6.05); pass (5.63) | mode=strict; mode=compat |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (5.29); pass (4.83) | pass (5.54); pass (5.48) | mode=strict; mode=compat |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (6.27); pass (3.97) | pass (6.64); pass (12.59) | mode=strict; mode=compat |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (4.11); pass (3.78) | pass (9.25); pass (6.69) | mode=strict; mode=compat |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | pass (3.7); pass (3.45) | pass (6.41); pass (5.88) | CLI {valid:false,error} mapped to synthetic PARSE_ERROR diagnostic; mode=strict; CLI {valid:false,error} mapped to synthetic PARSE_ERROR diagnostic; mode=compat |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (3.92); pass (3.59) | pass (6.54); pass (6) | mode=strict; mode=compat |

#### `search_snapshots`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (9.15) | pass (12.12) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `docs/sample-cli.warc.gz` | pass (6.72) | pass (7.66) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `docs/sample-timemachine.wacz` | pass (8.49) | pass (8.57) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example.warc` | pass (6.92) | pass (7.68) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example.warc.gz` | pass (7.75) | pass (7.32) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (7.04) | pass (7.28) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (6.4) | pass (10.21) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (8.01) | pass (7.35) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (7.6) | pass (9.39) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/replayweb/example.wacz` | pass (14.44) | pass (11.94) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (7.21) | pass (13.24) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (6.07) | pass (7.35) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-digest.warc` | pass (6.47) | pass (8.82) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-trunc.warc` | expected-error (3) | expected-error (4.25) | CLI inspect failed; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (5.55) | pass (12.1) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | expected-error (3.64) | expected-error (4.72) | CLI inspect failed; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (9.22) | pass (6.75) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (7) | pass (9.29) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (7.27) | pass (7.88) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (5.85) | pass (8.46) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (5.49) | pass (10.39) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | expected-error (2.81) | expected-error (5.16) | CLI inspect failed; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (5.81) | pass (9.15) | CLI index timestamps are 14 digits; MCP pads to 17 digits (normalized) |

#### `get_snapshot`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (5.94); pass (4.76); pass (4.78) | pass (9.04); pass (6.95); pass (6.18) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=url; CLI snaps… |
| `docs/sample-cli.warc.gz` | pass (3.5); pass (3.71); pass (3.73) | pass (7.49); pass (6.48); pass (6.14) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=url; CLI snaps… |
| `docs/sample-timemachine.wacz` | pass (4.64); pass (4.94); pass (4.79) | pass (6.84); pass (5.81); pass (5.37) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=url; CLI snaps… |
| `fixtures/interop/warcio/example.warc` | pass (3.99); pass (3.91); pass (3.56); pass (3.49) | pass (4.7); mismatch (4.53); pass (4.78); mismatch (5.37) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=url; CLI snaps… |
| `fixtures/interop/warcio/example.warc.gz` | pass (4.09); pass (4.07); mismatch (3.92); pass (3.96) | pass (4.79); pass (4.85); mismatch (4.56); pass (4.52) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=url; get_snaps… |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (4.39); mismatch (3.41); mismatch (3.77) | pass (5.66); mismatch (5.15); mismatch (5.01) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; get_snapshot.record_type mismatch (url): mcp="metadata" cli="response"; get_snap… |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (18.54); mismatch (4.4); mismatch (4.32) | pass (6.31); mismatch (6.56); mismatch (5.99) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; get_snapshot.record_type mismatch (url): mcp="request" cli="response"; get_snaps… |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (4.15); pass (4.05); pass (3.91) | pass (4.58); mismatch (4.4); mismatch (4.47) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=url; CLI snaps… |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (7.02); mismatch (4.2); mismatch (26.57); mismatch (4.57) | pass (5.07); pass (4.89); mismatch (5); pass (4.64) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; get_snapshot.record_type mismatch (url): mcp="request" cli="revisit"; get_snapsh… |
| `fixtures/interop/replayweb/example.wacz` | pass (23.14); mismatch (9.17); mismatch (8.65) | pass (9.89); mismatch (10.95); mismatch (9.31) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; get_snapshot.record_type mismatch (url): mcp="request" cli="response"; get_snaps… |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (3.46); mismatch (3.64); mismatch (3.27) | pass (10.97); mismatch (9.25); mismatch (8.27) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; get_snapshot.record_type mismatch (url): mcp="request" cli="response"; get_snaps… |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (3.75); pass (4.21); pass (3.94) | pass (31.86); pass (7.22); pass (6.31) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=url; CLI snaps… |
| `fixtures/interop/warcio/example-digest.warc` | mismatch (3.3) | mismatch (6.91) | get_snapshot.mime mismatch (snapshot_id): mcp="application/http" cli=null; CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (3.2); mismatch (3.32); mismatch (2.92); mismatch (2.97) | pass (4.84); mismatch (4.59); mismatch (5.08); mismatch (4.53) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; get_snapshot.record_type mismatch (url): mcp="request" cli="revisit"; get_snapsh… |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (3.3) | pass (4.72) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (3.63); mismatch (3.58); mismatch (3.42) | pass (4.74); pass (4.82); pass (4.73) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; get_snapshot.record_type mismatch (url): mcp="request" cli="response"; get_snaps… |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (4.3); mismatch (3.97); mismatch (3.59) | pass (4.74); mismatch (4.57); mismatch (4.44) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; get_snapshot.record_type mismatch (url): mcp="request" cli="response"; get_snaps… |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (3.07) | pass (4.99) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (3.55); pass (3.37); pass (3.52) | pass (6.31); pass (6.33); pass (6.06) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=url; CLI snaps… |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (3.72); pass (3.91); pass (3.58) | pass (5.73); pass (5.62); pass (5.84) | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=snapshot_id; CLI snapshot timestamp 14 digits; MCP pads to 17 digits; selector=url; CLI snaps… |

#### `compare_snapshots`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (8.9); pass (6.75) | pass (9.22); pass (7.57) | same snapshot; pair |
| `docs/sample-cli.warc.gz` | pass (5.95); pass (6.16) | pass (10.48); pass (9.94) | same snapshot; pair |
| `docs/sample-timemachine.wacz` | pass (7.98); pass (7.91) | pass (7.94); pass (8.31) | same snapshot; pair |
| `fixtures/interop/warcio/example.warc` | pass (5.51); pass (5.56) | pass (8.25); pass (8.64) | same snapshot; pair |
| `fixtures/interop/warcio/example.warc.gz` | pass (6.89); pass (7.37) | pass (6.76); pass (7.09) | same snapshot; pair |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (7.31) | pass (8.78) | same snapshot |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (7.5); mismatch (8.39) | pass (10.39); mismatch (10.46) | same snapshot; compare.left.mime mismatch: mcp=text/dns cli=null; pair |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (6.51) | pass (7.53) | same snapshot |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (7.49); pass (6.67) | pass (7.15); pass (7.49) | same snapshot; pair |
| `fixtures/interop/replayweb/example.wacz` | pass (17.21); pass (16.94) | pass (14.9); pass (16.2) | same snapshot; pair |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (5.99); pass (6.04) | pass (10.66); pass (9.41) | same snapshot; pair |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (5.91) | pass (8.55) | same snapshot |
| `fixtures/interop/warcio/example-digest.warc` | mismatch (5.66) | mismatch (12.85) | compare.left.mime mismatch: mcp=application/http cli=null; compare.right.mime mismatch: mcp=application/http cli=null; same snapshot |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (5.94); pass (5.66) | pass (6.62); pass (7.3) | same snapshot; pair |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (6.28) | pass (7.12) | same snapshot |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (5.97) | pass (7.02) | same snapshot |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (7.67); pass (7.8) | pass (6.71); pass (7.06) | same snapshot; pair |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (5.74) | pass (7.89) | same snapshot |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (26.19) | pass (9.83) | same snapshot |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no snapshots (search failed or empty index) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (6.17); pass (6.07) | pass (9.78); pass (8.71) | same snapshot; pair |

#### `extract_content`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (154.76) | pass (154.84) |  |
| `docs/sample-cli.warc.gz` | pass (152.26) | pass (156.57) |  |
| `docs/sample-timemachine.wacz` | pass (154.41) | pass (155.02) |  |
| `fixtures/interop/warcio/example.warc` | pass (152.62) | pass (154.77) |  |
| `fixtures/interop/warcio/example.warc.gz` | pass (152.63) | pass (153.14) |  |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (152.26) | pass (153.24) |  |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (152) | pass (155.36) |  |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (152.58) | pass (154.72) |  |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (153.18) | pass (160.9) |  |
| `fixtures/interop/replayweb/example.wacz` | pass (154.04) | pass (153.08) |  |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (152.93) | pass (156.86) |  |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (152.47) | pass (155.07) |  |
| `fixtures/interop/warcio/example-digest.warc` | pass (152.69) | pass (155.7) |  |
| `fixtures/interop/warcio/example-trunc.warc` | expected-error (151.73) | expected-error (153.52) | CLI extract exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (152.23) | pass (154.41) |  |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | expected-error (152.68) | expected-error (153.58) | CLI extract exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (152.7) | pass (154.18) |  |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (151.93) | pass (153.31) |  |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (151.61) | pass (154.13) |  |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (153.14) | pass (153.97) |  |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (152.91) | pass (156.22) |  |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | expected-error (151.96) | expected-error (155.77) | CLI extract exit=1; MCP error E_ARCHIVE_CORRUPT |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (152.44) | pass (154.95) |  |

#### `analyze_corpus_quality`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (153.74) | pass (155.12) | source=artifact |
| `docs/sample-cli.warc.gz` | pass (153.17) | pass (157) | source=artifact |
| `docs/sample-timemachine.wacz` | pass (152.34) | pass (155.11) | source=artifact |
| `fixtures/interop/warcio/example.warc` | pass (152.83) | pass (154.76) | source=artifact |
| `fixtures/interop/warcio/example.warc.gz` | pass (152.96) | pass (154.43) | source=artifact |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (152.56) | pass (154.55) | source=artifact |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (153.56) | pass (155.88) | source=artifact |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (152.9) | pass (154.86) | source=artifact |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (153.42) | pass (154.7) | source=artifact |
| `fixtures/interop/replayweb/example.wacz` | pass (153.1) | pass (155.18) | source=artifact |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (153.48) | pass (155.78) | source=artifact |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (153.41) | pass (156.11) | source=artifact |
| `fixtures/interop/warcio/example-digest.warc` | pass (152.84) | pass (154.58) | source=artifact |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (152.73) | pass (157.54) | source=artifact |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (152.93) | pass (154.9) | source=artifact |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (153.21) | pass (154.77) | source=artifact |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (153.21) | pass (155.5) | source=artifact |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (152.26) | pass (155.93) | source=artifact |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (153.36) | pass (227.83) | source=artifact |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (152.89) | pass (155.54) | source=artifact |

#### `deduplicate_corpus`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (202.93) | pass (155.4) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `docs/sample-cli.warc.gz` | pass (152.72) | pass (156.31) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `docs/sample-timemachine.wacz` | pass (152.63) | pass (154.97) | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/example.warc` | pass (153.19) | pass (154.11) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/example.warc.gz` | pass (153.22) | pass (154.46) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (152.42) | pass (154.07) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (153.01) | pass (153.8) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (152.48) | pass (154.52) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (153.69) | pass (155.2) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/replayweb/example.wacz` | pass (153.65) | pass (154.07) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (153.04) | pass (154.75) | method=hybrid |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (153.61) | pass (155.53) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/example-digest.warc` | pass (153.32) | pass (156.53) | method=hybrid |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (152.59) | pass (154.74) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (152.48) | pass (154.65) | method=hybrid |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (152.57) | pass (154.55) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (179.98) | pass (155.42) | method=hybrid |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (152.74) | pass (154.17) | method=hybrid |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (152.93) | pass (157.94) | method=hybrid |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (154.01) | pass (206.57) | CLI report has 1 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid |

#### `export_dataset`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (152.48) | pass (155.94) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (ti… |
| `docs/sample-cli.warc.gz` | pass (153.84) | pass (155.26) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (ti… |
| `docs/sample-timemachine.wacz` | pass (153.33) | pass (154.51) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (ti… |
| `fixtures/interop/warcio/example.warc` | pass (155.68) | pass (154.59) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (ti… |
| `fixtures/interop/warcio/example.warc.gz` | pass (152.47) | pass (154.34) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (ti… |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (151.74) | pass (154.87) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (ti… |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (152.8) | pass (154.9) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (ti… |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (153.6) | pass (154.96) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (ti… |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (212.93) | pass (154.01) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (ti… |
| `fixtures/interop/replayweb/example.wacz` | pass (151.97) | pass (154.19) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (ti… |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (152.82) | pass (155.74) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (152.73) | pass (156.33) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (ti… |
| `fixtures/interop/warcio/example-digest.warc` | pass (153.4) | pass (153.94) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-trunc.warc` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (152.85) | pass (155.02) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (ti… |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (153.06) | pass (155.01) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (153.49) | pass (154.08) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (ti… |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (153.58) | pass (155.14) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (152.85) | pass (153.65) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (152.99) | pass (157.22) | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); format=jsonl.gz |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | skipped (0) | skipped (0) | no corpus artifact (extract failed) |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (154.09) | pass (156.9) | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (ti… |

#### `get_job_status`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |
| `docs/sample-cli.warc` | pass (2.38); pass (1.22); pass (0.71); pass (0.66); pass (0.79) | pass (4.45); pass (3.43); pass (2.73); pass (2.62); pass (2.28) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `docs/sample-cli.warc.gz` | pass (0.55); pass (0.55); pass (0.54); pass (0.66); pass (0.59) | pass (2.17); pass (1.94); pass (2.34); pass (3.66); pass (1.8) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `docs/sample-timemachine.wacz` | pass (0.53); pass (0.56); pass (0.51); pass (0.56); pass (0.83) | pass (1.62); pass (1.69); pass (1.58); pass (1.61); pass (1.59) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example.warc` | pass (0.48); pass (0.5); pass (0.49); pass (0.53); pass (0.54) | pass (1.6); pass (1.83); pass (1.63); pass (1.72); pass (1.6) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example.warc.gz` | pass (0.55); pass (0.57); pass (0.54); pass (0.61); pass (2.01) | pass (1.55); pass (1.79); pass (1.55); pass (1.73); pass (1.63) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz` | pass (0.56); pass (0.58); pass (0.54); pass (0.6); pass (0.7) | pass (1.61); pass (1.77); pass (1.5); pass (1.64); pass (1.65) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | pass (0.55); pass (0.55); pass (0.53); pass (0.55); pass (0.56) | pass (1.55); pass (1.52); pass (1.49); pass (1.43); pass (1.65) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/py-wacz/valid_example_2.wacz` | pass (0.45); pass (0.54); pass (0.55); pass (0.57); pass (0.53) | pass (1.44); pass (1.75); pass (2.72); pass (1.54); pass (1.51) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/py-wacz/generated-example.wacz` | pass (0.49); pass (0.51); pass (0.52); pass (0.62); pass (0.54) | pass (1.52); pass (1.47); pass (1.48); pass (1.5); pass (1.58) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/replayweb/example.wacz` | pass (0.46); pass (0.57); pass (0.54); pass (0.51); pass (0.57) | pass (1.62); pass (1.5); pass (1.44); pass (1.5); pass (1.47) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/replayweb/iframetest.wacz` | pass (0.5); pass (0.56); pass (0.51); pass (0.6); pass (0.59) | pass (1.45); pass (1.49); pass (1.49); pass (1.54); pass (1.48) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-iana.org-chunked.warc` | pass (0.49); pass (0.55); pass (0.53); pass (0.58); pass (0.52) | pass (1.43); pass (1.4); pass (1.4); pass (1.44); pass (1.67) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-digest.warc` | pass (0.49); pass (0.52); pass (0.53); pass (0.62); pass (0.6) | pass (1.39); pass (1.44); pass (1.48); pass (1.63); pass (1.47) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-trunc.warc` | pass (0.51) | pass (2.51) | job for validate_archive |
| `fixtures/interop/warcio/example-bad-non-chunked.warc.gz` | pass (0.47); pass (0.52); pass (0.53); pass (0.61); pass (0.56) | pass (1.49); pass (1.6); pass (1.54); pass (1.58); pass (1.56) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-wrong-chunks.warc.gz` | pass (0.48) | pass (1.44) | job for validate_archive |
| `fixtures/interop/warcio/example-space-in-target-uri.warc.gz` | pass (0.43); pass (0.69); pass (0.56); pass (0.57); pass (0.53) | pass (1.43); pass (1.43); pass (1.35); pass (1.42); pass (1.53) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz` | pass (0.48); pass (0.49); pass (0.56); pass (1.54); pass (0.6) | pass (1.46); pass (1.42); pass (1.43); pass (1.74); pass (1.47) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/post-test.warc.gz` | pass (0.5); pass (0.56); pass (0.53); pass (0.5); pass (0.51) | pass (1.45); pass (1.41); pass (1.93); pass (1.56); pass (1.45) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/warcio/example-resource.warc.gz` | pass (0.43); pass (0.54); pass (0.5); pass (0.54); pass (0.49) | pass (2.79); pass (1.89); pass (1.79); pass (4.16); pass (2.18) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/py-wacz/example-resource.warc.gz` | pass (0.48); pass (0.51); pass (0.52); pass (0.5); pass (0.51) | pass (1.68); pass (1.82); pass (2.59); pass (1.63); pass (1.65) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |
| `fixtures/interop/py-wacz/invalid_example_1.wacz` | pass (0.48) | pass (1.56) | job for validate_archive |
| `fixtures/interop/warcio/example-bad.warc.gz.bad` | pass (0.59); pass (0.58); pass (0.56); pass (0.63); pass (0.59) | pass (1.49); pass (1.45); pass (1.45); pass (1.48); pass (1.51) | job for validate_archive; job for extract_content; job for analyze_corpus_quality; job for deduplicate_corpus; job for export_dataset |

#### `cancel_job`

| Fixture | stdio | HTTP | Notes |
| --- | --- | --- | --- |

### Variant and negative cases

| Tool | Fixture | Transport | Result | Timing (ms) | Notes |
| --- | --- | --- | --- | ---: | --- |
| `register_archive` | `docs/sample-cli.warc` | stdio | pass | 4.36 | repeat register deduplicated=true |
| `extract_content` | `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | stdio | pass | 153.4 | artifact jsonl.gz decompressed bytes identical to CLI output; compressed bytes differ; artifact_format=jsonl.gz |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 151.88 | preview_documents=0 |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 152.6 | allowed_languages=zh |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 153.61 | min_chars=490 |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 153.76 | max_documents=1 |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 152.43 | filter.url_prefix=zh |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 153.48 | filter.from/to=202612 |
| `extract_content` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 153.59 | filter.mime=text/html |
| `extract_content` | `fixtures/interop/warcio/example-iana.org-chunked.warc` | stdio | expected-error | 152.24 | require_valid=true -> E_VALIDATION_FAILED |
| `analyze_corpus_quality` | `docs/sample-timemachine.wacz` | stdio | pass | 152.46 | source=archive |
| `analyze_corpus_quality` | `docs/sample-timemachine.wacz` | stdio | expected-error | 1.17 | filter with artifact source -> E_INVALID_ARGUMENT |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | stdio | pass | 154.1 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=exact |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | stdio | pass | 154.67 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=simhash keep=longest |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | stdio | pass | 154.78 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=minhash keep=highest_quality |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | stdio | pass | 153.34 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid keep=longest |
| `export_dataset` | `docs/sample-timemachine.wacz` | stdio | pass | 152.75 | format=jsonl fields=url,title,text no-provenance |
| `export_dataset` | `docs/sample-timemachine.wacz` | stdio | pass | 154.22 | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP proven… |
| `export_dataset` | `docs/sample-timemachine.wacz` | stdio | expected-error | 152.84 | max_documents=1 -> E_LIMIT_EXCEEDED (details.limit=--max-documents) |
| `export_dataset` | `docs/sample-timemachine.wacz` | stdio | schema-error | 1.04 | schema validation rejected unknown field without error envelope/provenance (known D1): MCP error -32602: Input validation error: Invalid arguments for tool export_dataset: Invalid… |
| `export_dataset` | `fixtures/interop/warcio/post-test.warc.gz` | stdio | pass | 152.31 | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); empty corpus |
| `compare_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 15.1 | binary auto -> metadata mode |
| `compare_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | expected-error | 13.62 | binary mode=text -> E_INVALID_ARGUMENT |
| `compare_snapshots` | `docs/sample-cli.warc` | stdio | pass | 5.73 | cross-archive sample-cli.warc vs .gz |
| `compare_snapshots` | `docs/sample-cli.warc` | stdio | pass | 6 | cross-archive different content |
| `get_snapshot` | `docs/sample-cli.warc.gz` | stdio | pass | 2.9 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; max_body_bytes=256 |
| `get_snapshot` | `docs/sample-cli.warc.gz` | stdio | pass | 2.83 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; include_body=false |
| `get_snapshot` | `docs/sample-timemachine.wacz` | stdio | pass | 3.3 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; body_encoding=base64 |
| `get_snapshot` | `fixtures/interop/warcio/example.warc` | stdio | pass | 2.89 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; revisit resolution |
| `get_snapshot` | `fixtures/interop/replayweb/example.wacz` | stdio | mismatch | 6.98 | get_snapshot.body.encoding mismatch (svg-auto): mcp="base64" cli="utf8"; get_snapshot.body.data mismatch (svg-auto): mcp="PD94bWwgdmVyc2lvbj0iMS4wIiBlbmNvZGluZz0iVVRGLTgiPz4KPCEtL… |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 4.47 | pagination limit=5: 6 pages, 29 unique items |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.54 | mime=text/html |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.65 | record_type=response |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.95 | url_prefix |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.68 | surt_prefix |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.54 | text=favicon |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.69 | status=200 |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 2.45 | sort=time_desc |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.91 | sort=time_asc |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | stdio | expected-error | 0.4 | cursor reused with different filter -> E_INVALID_ARGUMENT |
| `extract_content` | `docs/sample-timemachine.wacz` | stdio | pass | 1.53 | async accepted |
| `get_job_status` | `docs/sample-timemachine.wacz` | stdio | pass | 152.15 | async poll succeeded; result matches sync extract |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 152.53 | cancel state=cancelled already_terminal=false |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | stdio | pass | 0.76 | idempotent second cancel already_terminal=true |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | stdio | expected-error | 0.48 | cancel succeeded job -> E_JOB_NOT_CANCELLABLE |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | stdio | expected-error | 0.32 | cancel unknown job -> E_NOT_FOUND |
| `register_archive` | `docs/sample-cli.warc` | http | pass | 3.87 | repeat register deduplicated=true |
| `extract_content` | `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz` | http | pass | 204.46 | artifact jsonl.gz decompressed bytes identical to CLI output; compressed bytes differ; artifact_format=jsonl.gz |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 153.55 | preview_documents=0 |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 154.7 | allowed_languages=zh |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 155.61 | min_chars=490 |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 154.57 | max_documents=1 |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 155.1 | filter.url_prefix=zh |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 154.23 | filter.from/to=202612 |
| `extract_content` | `fixtures/interop/replayweb/example.wacz` | http | pass | 155.65 | filter.mime=text/html |
| `extract_content` | `fixtures/interop/warcio/example-iana.org-chunked.warc` | http | expected-error | 153.25 | require_valid=true -> E_VALIDATION_FAILED |
| `analyze_corpus_quality` | `docs/sample-timemachine.wacz` | http | pass | 154.7 | source=archive |
| `analyze_corpus_quality` | `docs/sample-timemachine.wacz` | http | expected-error | 2.31 | filter with artifact source -> E_INVALID_ARGUMENT |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | http | pass | 154.18 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=exact |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | http | pass | 155.26 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=simhash keep=longest |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | http | pass | 154.76 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=minhash keep=highest_quality |
| `deduplicate_corpus` | `docs/sample-timemachine.wacz` | http | pass | 154.76 | CLI report has 3 singleton cluster(s); MCP preview filters to duplicate clusters (size>=2) per contract; method=hybrid keep=longest |
| `export_dataset` | `docs/sample-timemachine.wacz` | http | pass | 154.7 | format=jsonl fields=url,title,text no-provenance |
| `export_dataset` | `docs/sample-timemachine.wacz` | http | pass | 154.79 | export part bytes differ only in _provenance.exported_at timestamp (gzip size/sha256 vary); manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP proven… |
| `export_dataset` | `docs/sample-timemachine.wacz` | http | expected-error | 154.58 | max_documents=1 -> E_LIMIT_EXCEEDED (details.limit=--max-documents) |
| `export_dataset` | `docs/sample-timemachine.wacz` | http | schema-error | 2.78 | schema validation rejected unknown field without error envelope/provenance (known D1): MCP error -32602: Input validation error: Invalid arguments for tool export_dataset: Invalid… |
| `export_dataset` | `fixtures/interop/warcio/post-test.warc.gz` | http | pass | 155.49 | manifest created_at/provenance/bytes/sha256 differ from CLI run (timestamp + MCP provenance); empty corpus |
| `compare_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 16.89 | binary auto -> metadata mode |
| `compare_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | expected-error | 15.7 | binary mode=text -> E_INVALID_ARGUMENT |
| `compare_snapshots` | `docs/sample-cli.warc` | http | pass | 8.14 | cross-archive sample-cli.warc vs .gz |
| `compare_snapshots` | `docs/sample-cli.warc` | http | mismatch | 7.14 | compare.right.http_status mismatch: mcp=null cli=200; compare.right.mime mismatch: mcp=application/http cli=text/html; compare.right.body_bytes mismatch: mcp=493 cli=1270; compare… |
| `get_snapshot` | `docs/sample-cli.warc.gz` | http | pass | 4.3 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; max_body_bytes=256 |
| `get_snapshot` | `docs/sample-cli.warc.gz` | http | pass | 4.21 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; include_body=false |
| `get_snapshot` | `docs/sample-timemachine.wacz` | http | pass | 4.84 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; body_encoding=base64 |
| `get_snapshot` | `fixtures/interop/warcio/example.warc` | http | pass | 4.3 | CLI snapshot timestamp 14 digits; MCP pads to 17 digits; revisit resolution |
| `get_snapshot` | `fixtures/interop/replayweb/example.wacz` | http | mismatch | 8.53 | get_snapshot.body.encoding mismatch (svg-auto): mcp="base64" cli="utf8"; get_snapshot.body.data mismatch (svg-auto): mcp="PD94bWwgdmVyc2lvbj0iMS4wIiBlbmNvZGluZz0iVVRGLTgiPz4KPCEtL… |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 11.13 | pagination limit=5: 6 pages, 29 unique items |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 1.5 | mime=text/html |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 1.92 | record_type=response |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 2.49 | url_prefix |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 2.19 | surt_prefix |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 1.81 | text=favicon |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 2.42 | status=200 |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 2.8 | sort=time_desc |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | pass | 2.51 | sort=time_asc |
| `search_snapshots` | `fixtures/interop/replayweb/example.wacz` | http | expected-error | 1.61 | cursor reused with different filter -> E_INVALID_ARGUMENT |
| `extract_content` | `docs/sample-timemachine.wacz` | http | pass | 2.55 | async accepted |
| `get_job_status` | `docs/sample-timemachine.wacz` | http | pass | 153.68 | async poll succeeded; result matches sync extract |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | http | pass | 154.56 | cancel state=cancelled already_terminal=false |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | http | pass | 4.26 | idempotent second cancel already_terminal=true |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | http | expected-error | 1.82 | cancel succeeded job -> E_JOB_NOT_CANCELLABLE |
| `cancel_job` | `fixtures/interop/replayweb/example.wacz` | http | expected-error | 1.48 | cancel unknown job -> E_NOT_FOUND |
| `register_archive` | `docs/sample-cli.warc` | http | expected-error | 1.58 | HTTP path source -> E_FORBIDDEN (http_path_source_forbidden) |
| `http_auth` | `n/a` | http | pass | 0.95 | missing bearer token -> HTTP 401 E_UNAUTHENTICATED |

### CLI baseline timings

| CLI command | Fixtures | p50 ms | p95 ms | Max ms |
| --- | ---: | ---: | ---: | ---: |
| `inspect` | 23 | 1.57 | 2.41 | 17.03 |
| `validate_strict` | 23 | 1.59 | 2.34 | 7.95 |
| `validate_compat` | 23 | 1.74 | 3.24 | 8.26 |
| `extract` | 23 | 3.04 | 4.27 | 7.18 |
| `quality` | 20 | 1.31 | 1.78 | 1.98 |
| `dedup` | 20 | 4.03 | 6.83 | 7.04 |

### Mismatch summary

| Severity | Tool | Kind | Count | Fixtures |
| --- | --- | --- | ---: | --- |
| P1 | `get_snapshot` | url-timestamp-selector-record-mismatch | 21 | `fixtures/interop/warcio/example.warc.gz`, `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz`, `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz`, `fixtures/interop/py-wacz/generated-example.wacz`, `fixtures/interop/replayweb/example.wacz`, `fixtures/interop/replayweb/iframetest.wacz`, `fixtures/interop/warcio/example-bad-non-chunked.warc.gz`, `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz`, `fixtures/interop/warcio/post-test.warc.gz`, `fixtures/interop/warcio/example.warc`, `fixtures/interop/py-wacz/valid_example_2.wacz` |
| P1 | `get_snapshot` | url-selector-record-mismatch | 15 | `fixtures/interop/commoncrawl/cc-main-2025-38-excerpt.warc.gz`, `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz`, `fixtures/interop/py-wacz/generated-example.wacz`, `fixtures/interop/replayweb/example.wacz`, `fixtures/interop/replayweb/iframetest.wacz`, `fixtures/interop/warcio/example-bad-non-chunked.warc.gz`, `fixtures/interop/warcio/example-wget-bad-target-uri.warc.gz`, `fixtures/interop/warcio/post-test.warc.gz`, `fixtures/interop/warcio/example.warc`, `fixtures/interop/py-wacz/valid_example_2.wacz` |
| P2 | `compare_snapshots` | cli-snapshot-index-mime | 4 | `fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz`, `fixtures/interop/warcio/example-digest.warc` |
| P2 | `get_snapshot` | cli-snapshot-index-mime | 2 | `fixtures/interop/warcio/example-digest.warc` |
| P1 | `export_dataset` | schema-error-envelope | 2 | `docs/sample-timemachine.wacz` |
| P2 | `get_snapshot` | cli-snapshot-body-encoding | 4 | `fixtures/interop/replayweb/example.wacz` |
| P1 | `compare_snapshots` | url-selector-record-mismatch | 1 | `docs/sample-cli.warc` |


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

**Severity P2**: metadata inconsistency only; record identity, offsets, and body bytes match. Affects `ia-blackbook-excerpt.warc.gz` and `example-digest.warc` in this run.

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

**Severity P2**: body bytes are intact and `decoded` is true; clients relying on `auto` UTF-8 text for SVG must base64-decode. Affects `replayweb/example.wacz` (both transports; explicit `svg-auto` variant and HTTP URL selector).

### F4 — P1 (known D1): schema validation bypasses error envelope/provenance

**Observed.** `export_dataset` with `fields: ["url", "bogus"]` returns `isError: true` with `structuredContent: null` and `content[0].text` = `MCP error -32602: Input validation error: Invalid arguments for tool export_dataset: Invalid enum value...`; no `ok/error/provenance` envelope. Confirmed on both transports (`docs/sample-timemachine.wacz`). This is the already-open P1 defect D1 recorded in [mcp/acceptance/defects.json](defects.json) and MOON-109; the real-world smoke confirms it with a real fixture.

**Reproduction.** Register `docs/sample-timemachine.wacz`, extract a corpus artifact, then call `export_dataset {"corpus_artifact_id": "<art_...>", "fields": ["url", "bogus"]}`.

### F5 — P2 (known D5): `E_LIMIT_EXCEEDED` details shape for `max_documents`

**Observed.** `export_dataset` with `max_documents: 1` on the 3-document `sample-timemachine.wacz` corpus returns `E_LIMIT_EXCEEDED` with message `corpus has 3 documents, exceeding --max-documents 1` and `details: {"limit": "--max-documents", "job_id": "...", "state": "failed", "attempt": 1, "max_attempts": 3}` — no `max`/`actual` and a CLI flag name instead of a limit name. This is the already-open P2 defect D5; the real-world smoke confirms it.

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
- The URL-selector finding is nondeterministic across archive IDs; the exact fixture/transport mismatch counts in the tables reflect this run's archive IDs. The 10-registration probe (6 response / 4 request) is the stability evidence.

## 8. Mismatch classification

Added as a docs-only follow-up to the report above (no `mcp/src/` or CLI changes). Re-ran the smoke on current `main` (`992235d`):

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
