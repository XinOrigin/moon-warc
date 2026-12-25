# MCP v0.9 Acceptance Suite

30 fixed tasks from [docs/mcp/acceptance-metrics.md](../../docs/mcp/acceptance-metrics.md) §4, a stdio runner, three workflow recipes, and synthetic fixtures. No new dependencies: Node built-ins plus the existing `mcp/` build.

## Layout

- `suite/A01.json` … `suite/C10.json` — task definitions (`id`, `workflow`, `tool`, `tools`, `input`, `steps`, `expected`, `assertions`).
- `tasks/A01.json` … `tasks/C10.json` — latest per-task results (envelopes, validation, assertions, timings).
- `workflows/*.json` — Archive Audit, Historical Change Analysis, Archive-to-Corpus recipes.
- `workflows.json` — latest per-workflow rollup.
- `summary.json`, `summary.md` — latest run summary (G5/G18 evidence).
- `fixtures/` — committed synthetic fixtures (`history.warc`, `history-alt.warc`, `quirks.warc`, `invalid.warc`, `truncated.warc`, `corpus.warc`). `big.warc` (8 MiB + 1 byte body), `large.warc.gz` (34 MB synthetic WARC.GZ), and `split.warc` (50 HTML documents whose extracted JSONL exceeds 1 MiB) are generated into a temp directory at run time.
- `runner.mjs` — stdio MCP client and assertion engine.

## Run

```bash
cd mcp && npm ci && npm run build
cd .. && moon build cmd/moon-warc --target native --release
node mcp/acceptance/runner.mjs --transport stdio --server-dir <server-checkout>
```

`--server-dir` defaults to this repository root; `--bin` overrides CLI discovery. `--only A01,H01` and `--workflow historical-change-analysis` filter tasks. `--transport http` is accepted as a Week 5 interface stub and records all tasks as pending (`http_transport_not_implemented_until_week5`).

The runner starts one server process with a fresh `MOON_WARC_HOME`, calls `initialize` (requesting protocol `2026-07-28`), `tools/list`, and `tools/call` for each step. Every envelope is checked for exact key sets, `isError` parity, `content[0].text` parity, `MAX_INLINE_BYTES`, provenance fields, `moon_warc_version` against the CLI, deterministic `snapshot_id` values, and tool-specific result shapes. Artifact-producing steps are verified against the files on disk: SHA-256 and size, sidecar `provenance.json` (including `request_id`, `inputs_hash`, and `generated_at` consistency with the envelope), export part decompression with selected fields and `_provenance`, dedup keep-policy semantics, and extract summary invariants. A01 sets `store_report: true` so artifact verification runs in the 19 runnable Week 2 tasks; C09 uses the generated `split.warc` to exercise `split_bytes` with multiple parts. Tasks whose required tools are absent from `tools/list` are marked `pending` with `missing_tools` instead of failing.

## Task definitions

Inputs and assertion values support `$REPO/...`, `$FIXTURE/...`, and `$<step>.<path>` references. Assertion ops: `eq`, `ne`, `gt`, `gte`, `sum_gte`, `lt`, `lte`, `exists`, `not_exists`, `contains`, `not_contains`, `matches`, `in`, `length_eq`, `length_gte`, `length_lte`, `type`, `has_code`, `not_has_code`, `every`, `some`. `length_*` works on arrays, strings, and object key counts. Result JSON replaces absolute paths with `$REPO`, `$SERVER`, `$FIXTURE`, `$GENERATED`, `$HOME`, and `$TMP`.

## Current coverage

With the Week 2 server (6 tools: `register_archive`, `inspect_archive`, `validate_archive`, `search_snapshots`, `get_snapshot`, `compare_snapshots`), A01–A08, A10, and H01–H10 run; A09 and C01–C10 are pending on `get_job_status`, `extract_content`, `analyze_corpus_quality`, `deduplicate_corpus`, `export_dataset`, and `cancel_job`. A10 uses a generated 34 MB synthetic WARC.GZ because the 31.5 MB Common Crawl excerpt is not in the repository.
