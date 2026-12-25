# MCP v0.9 Acceptance Suite

30 fixed tasks from [docs/mcp/acceptance-metrics.md](../../docs/mcp/acceptance-metrics.md) §4, a stdio + Streamable HTTP runner, three workflow recipes, and synthetic fixtures. No new dependencies: Node built-ins plus the existing `mcp/` build.

## Layout

- `suite/A01.json` … `suite/C10.json` — task definitions (`id`, `workflow`, `tool`, `tools`, `input`, `steps`, `expected`, `assertions`).
- `tasks/A01.json` … `tasks/C10.json` — latest per-task results (envelopes, validation, assertions, timings).
- `workflows/*.json` — Archive Audit, Historical Change Analysis, Archive-to-Corpus recipes.
- `workflows.json` — latest per-workflow rollup.
- `summary.json`, `summary.md` — latest stdio run summary (G5/G18 evidence).
- `http/tasks/*.json`, `http/summary.json`, `http/summary.md`, `http/workflows.json` — latest HTTP run evidence, kept separate so stdio results are not clobbered.
- `fixtures/` — committed synthetic fixtures (`history.warc`, `history-alt.warc`, `quirks.warc`, `invalid.warc`, `truncated.warc`, `corpus.warc`). `big.warc` (8 MiB + 1 byte body), `large.warc.gz` (34 MB synthetic WARC.GZ), and `split.warc` (50 HTML documents whose extracted JSONL exceeds 1 MiB) are generated into a temp directory at run time.
- `runner.mjs` — stdio + Streamable HTTP MCP client and assertion engine.
- `latency.json` — G16 sync latency p95 over 20 runs per tool (inspect/validate/search/get/compare/job submit).
- `throughput.json` — G17 job throughput and 34 MB synthetic WARC.GZ index timing.
- `core-regression.json` — G13 MoonBit check/test/fmt, `.mbti` diff, interop 24/24, docs/bench/notice/package gates.
- `defects.json` — G7 defect triage (0 open P0/P1).
- `hosts.json` — G2 host detection and raw JSON-RPC / official SDK validator runs (G2 blocked when no independent host is installed).
- `ci.json` — G14 release PR CI run URLs (filled after the PR opens).

## Run

```bash
cd mcp && npm ci && npm run build
cd .. && moon build cmd/moon-warc --target native --release
node mcp/acceptance/runner.mjs --transport stdio --server-dir <server-checkout>
node mcp/acceptance/runner.mjs --transport http --server-dir <server-checkout>
```

`--server-dir` defaults to this repository root; `--bin` overrides CLI discovery. `--only A01,H01` and `--workflow historical-change-analysis` filter tasks. `--out`, `--summary`, `--summary-md`, and `--workflows-out` override output paths; HTTP mode defaults to `mcp/acceptance/http/` (`tasks/`, `summary.json`, `summary.md`, `workflows.json`) so stdio evidence is preserved.

The runner starts one server process with a fresh `MOON_WARC_HOME`, calls `initialize` (requesting protocol `2026-07-28`), `tools/list`, and `tools/call` for each step. Every envelope is checked for exact key sets, `isError` parity, `content[0].text` parity, `MAX_INLINE_BYTES`, provenance fields, `moon_warc_version` against the CLI, deterministic `snapshot_id` values, and tool-specific result shapes. Artifact-producing steps are verified against the files on disk: SHA-256 and size, sidecar `provenance.json` (including `request_id`, `inputs_hash`, and `generated_at` consistency with the envelope), export part decompression with selected fields and `_provenance`, dedup keep-policy semantics, and extract summary invariants. A01 sets `store_report: true` so artifact verification runs in the 30-task suite; C09 uses the generated `split.warc` to exercise `split_bytes` with multiple parts. Tasks whose required tools are absent from `tools/list` are marked `pending` with `missing_tools` instead of failing.

HTTP mode starts the server with `--transport http --host 127.0.0.1 --port <free>` and a random bootstrap bearer token (`MOON_WARC_HTTP_TOKEN`), with rate limits raised to the hard caps for the run (`MOON_WARC_HTTP_RATE_LIMIT_RPM=600`, `MOON_WARC_HTTP_JOB_SUBMIT_RPM=120`). Because HTTP rejects local `path` sources, the runner starts a local HTTPS fixture server (self-signed test certificate generated with `openssl`), rewrites `register_archive` `path` inputs to `url` inputs, and passes `MOON_WARC_TEST_ALLOW_ORIGIN` plus `NODE_EXTRA_CA_CERTS` to the server. This adaptation is recorded in the HTTP summary (`adaptations`). Use `--url http://127.0.0.1:PORT/mcp --token mwc_...` to run against an already-running server instead of spawning one.

## Task definitions

Inputs and assertion values support `$REPO/...`, `$FIXTURE/...`, and `$<step>.<path>` references. Assertion ops: `eq`, `ne`, `gt`, `gte`, `sum_gte`, `lt`, `lte`, `exists`, `not_exists`, `contains`, `not_contains`, `matches`, `in`, `length_eq`, `length_gte`, `length_lte`, `type`, `has_code`, `not_has_code`, `every`, `some`. `length_*` works on arrays, strings, and object key counts. Result JSON replaces absolute paths with `$REPO`, `$SERVER`, `$FIXTURE`, `$GENERATED`, `$HOME`, and `$TMP`.

## Current coverage

All 12 tools are registered and callable on both transports. The committed stdio run is **30/30 passed, 0 failed, 0 pending** (`summary.json`, server commit `c89a029`, CLI `0.8.8`, Node `v24.24.0`); the HTTP run is **30/30** and its refreshed evidence is in PR #78 (`http/`). A10 uses a generated 34 MB synthetic WARC.GZ because the 31.5 MB Common Crawl excerpt is not in the repository.

Release evidence scripts (run from the repository root after building the CLI and `mcp/`):

```bash
node mcp/scripts/latency.mjs
node mcp/scripts/throughput.mjs
node mcp/scripts/core-regression.mjs
node mcp/scripts/hosts.mjs
```
