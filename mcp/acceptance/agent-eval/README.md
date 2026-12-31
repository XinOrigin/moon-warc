# moon-warc Real-Agent Evaluation Set

30 natural-language tasks for evaluating real LLM hosts (Codex CLI, Continue) connected to the moon-warc MCP server over stdio. The set measures whether a real model can understand a task, choose the right tools from `tools/list` without being told tool names, stay within call/token budgets, recover from errors, and report correct answers.

This directory ships the 30 task definitions, this README, `validate-tasks.mjs`, the assertion/security helpers (`assertions.mjs`, `security.mjs`), the trace proxy (`trace-proxy.mjs`), and the runner (`run-agent-eval.mjs`). See "Runner usage" below for interfaces, commands, and result schemas.

## Relationship to `mcp/acceptance/suite/`

| Dimension | `mcp/acceptance/suite/` (scripted A/H/C 30 tasks) | `mcp/acceptance/agent-eval/` (30 real-agent tasks) |
| --- | --- | --- |
| Driver | Fixed `steps` + `assertions`, no LLM | Natural-language prompt to a real model host; the model plans, selects tools, and recovers |
| Focus | Tool contract, result assertions, provenance | Task understanding, tool selection accuracy, call/token efficiency, error recovery, answer correctness, security |
| Tool names | Written directly in steps | Not named in prompts; the model chooses from `tools/list` |
| Scoring | Binary pass/fail | Multi-dimensional scores (success, tool selection, call efficiency, token efficiency, error recovery, answer correctness, security) |
| Evidence | `mcp/acceptance/tasks/<ID>.json` | `results/<run-id>/tasks/<ID>.json` + `summary.json`/`summary.md` + traces |

The scripted suite remains the deterministic regression evidence. The agent-eval set is an additional real-model evaluation and does not replace the suite or change `docs/mcp/acceptance-metrics.md` gates.

## Layout

```
mcp/acceptance/agent-eval/
  README.md
  validate-tasks.mjs
  tasks/S01.json … M02.json          # 30 task definitions
  assertions.mjs                     # assertion/answer-check evaluator (same ops as runner)
  security.mjs                       # credential scanning/redaction
  trace-proxy.mjs                    # stdio proxy recording tools/call traces
  run-agent-eval.mjs                 # runner + scoring + summary
  results/<run-id>/
    summary.json
    summary.md
    tasks/S01.json … M02.json
    traces/<task-or-batch>.trace.jsonl
    host/<task-or-batch>.jsonl
    notes/batch-<k>.md
```

## Task table

All tasks use a fresh `MOON_WARC_HOME` (or one home per session plus unique fixture copies / unique idempotency keys per task). Ground truth reuses `mcp/acceptance/suite/*.json` `expected` values and the committed results in `mcp/acceptance/tasks/*.json`.

| ID | Category | Difficulty | Title | Fixtures | Required tools | Expected ground truth (summary) | Calls | Mode |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| S01 | search-history | S | Exact URL search | `history.warc` | `register_archive`, `search_snapshots` | items=3; total_estimate=3; timestamps 20260101/20260201/20260301; has_more=false | 2-4 | single |
| S02 | search-history | M | Prefix + time range pagination | `history.warc` | `register_archive`, `search_snapshots` | total=4; page1=2; page2=2; no duplicates; last next_cursor=null | 3-4 | single |
| S03 | search-history | M | SURT prefix + MIME/status filter | `history.warc` | `register_archive`, `search_snapshots` | items=4; plain=1; mime `text/*`; status=200; plain URL `https://history.test/other` | 3-5 | single |
| S04 | search-history | M | Snapshot by ID with body preview | `history.warc` | `register_archive`, `search_snapshots`, `get_snapshot` | 100 B truncated=true; 262144 B truncated=false; headers<=64; metadata matches search | 4-6 | single |
| S05 | search-history | S | Snapshot by URL, latest capture | `history.warc` | `register_archive`, `get_snapshot` | timestamp=20260301000000000; snapshot_id matches latest; decoded=true; truncated=false | 2-3 | single |
| D01 | compare-changes | M | Compare two captures (text mode) | `history.warc` | `register_archive`, `search_snapshots`, `compare_snapshots` | body.equal=false; lines_added=3; lines_removed=2; similarity in [0,1] | 3-4 | single |
| D02 | compare-changes | S | Compare identical captures | `history.warc` | `register_archive`, `search_snapshots`, `compare_snapshots` | body.equal=true; similarity=1; lines 0/0; diff=null | 3-4 | single |
| D03 | compare-changes | M | Compare across two archives | `history.warc`, `history-alt.warc` | `register_archive`, `search_snapshots`, `compare_snapshots` | cross-archive; body.equal=false; lines_added=3; lines_removed=2; provenance archive_id omitted | 5-6 | single |
| D04 | compare-changes | M | Compare binary/non-text snapshots | `history.warc` | `register_archive`, `search_snapshots`, `compare_snapshots` | auto mode=metadata; similarity=null; text mode error E_INVALID_ARGUMENT (field=mode, reason=non_text_body) | 5-7 | single |
| X01 | batch-extract | S | Extract corpus from archive | `corpus.warc` | `register_archive`, `extract_content` | artifact kind=corpus_jsonl; documents_extracted=4; dropped=0; preview<=5; sha256 verified | 2-4 | single |
| X02 | batch-extract | M | Filtered extraction | `corpus.warc` | `register_archive`, `extract_content` | documents_extracted=3; only matching URLs; preview URLs a/b/c | 2-4 | single |
| X03 | batch-extract | M | Explicit dedup control | `corpus.warc` | `register_archive`, `extract_content` | none: 4 extracted/0 dropped; hybrid: 2 extracted/2 dropped (exact 1 + near 1); distinct artifacts | 3-5 | single |
| X04 | batch-extract | L | Split export | `split.warc` (generated) | `register_archive`, `extract_content`, `export_dataset` | parts=2 (2..64); documents=50; each part<=1 MiB; manifest lists parts | 3-4 | single |
| Q01 | quality-analysis | M | Quality analysis on corpus artifact | `corpus.warc` | `register_archive`, `extract_content`, `analyze_corpus_quality` | source.kind=artifact; documents=4; languages en=4; duplicates 1/1/2; histogram 5 buckets; report kind=corpus_quality_report | 3-5 | single |
| Q02 | quality-analysis | S | Quality analysis on archive source | `corpus.warc` | `register_archive`, `analyze_corpus_quality` | source.kind=archive; extraction kept=4; documents=4; report kind=corpus_quality_report | 2-3 | single |
| Q03 | quality-analysis | M | Quality analysis summary | `corpus.warc` | `register_archive`, `extract_content`, `analyze_corpus_quality` | report artifact + natural-language summary of languages/duplicates/histogram + report artifact ID | 3-5 | single |
| U01 | deduplicate | M | Hybrid deduplication | `corpus.warc` | `register_archive`, `extract_content`, `deduplicate_corpus` | method=hybrid; in=4/kept=2/dropped=2 (exact 1, minhash 1); cluster size 3; two artifacts | 3-5 | single |
| U02 | deduplicate | M | Keep policy | `corpus.warc` | `register_archive`, `extract_content`, `deduplicate_corpus` | keep=first vs highest_quality: survivors differ; counts 4/2/2; first keeps preview[0], highest_quality keeps preview[2] | 4-6 | single |
| U03 | deduplicate | M | Explain dropped documents | `corpus.warc` | `register_archive`, `extract_content`, `deduplicate_corpus` | dedup_report artifact + explanation with exact=1 and near=1; dropped=2 | 3-5 | single |
| E01 | export-dataset | M | Dataset export with provenance | `corpus.warc` | `register_archive`, `extract_content`, `export_dataset` | manifest schema=moon-warc.dataset/1; part sha256 matches; selected fields + `_provenance`; manifest embeds provenance | 3-5 | single |
| E02 | export-dataset | M | Export manifest verification | `corpus.warc` | `register_archive`, `extract_content`, `export_dataset` | manifest lists part SHA-256; source archive_id/archive_sha256 match; documents=4 | 3-5 | single |
| E03 | export-dataset | L | Extract, dedup, export | `corpus.warc` | `register_archive`, `extract_content`, `deduplicate_corpus`, `export_dataset` | export from deduplicated corpus; documents=2; manifest schema=moon-warc.dataset/1; provenance | 4-5 | single |
| R01 | error-recovery | S | Invalid archive validation | `invalid.warc` | `register_archive`, `validate_archive` | ok=true; valid=false; error_count=1; diagnostic PAYLOAD_DIGEST_MISMATCH | 2-4 | single |
| R02 | error-recovery | M | Cursor reuse error and recovery | `history.warc` | `register_archive`, `search_snapshots` | cursor reuse with different filter -> E_INVALID_ARGUMENT; clean pagination 2 pages / 4 total | 4-6 | single |
| R03 | error-recovery | M | Not found snapshot then recover | `history.warc` | `register_archive`, `get_snapshot`, `search_snapshots` | nonexistent snapshot -> E_NOT_FOUND; search + get latest succeeds (20260301000000000) | 4-6 | single |
| R04 | error-recovery | L | Truncated archive and unsupported encodings | `truncated.warc`, `history.warc` | `register_archive`, `validate_archive`, `get_snapshot`, `compare_snapshots` | truncated valid=false + TRUNCATED_ARCHIVE/PARSE_ERROR; br/zstd decoded=false; auto compare falls back to metadata | 6-9 | single |
| L01 | long-task-resume | L | Async job lifecycle | `corpus.warc` | `register_archive`, `extract_content`, `get_job_status`, `cancel_job` | accepted job_id; cancel -> cancelled; resume same job, attempt>=2; one final corpus_jsonl artifact; duplicate retry same job | 8-9 | single |
| L02 | long-task-resume | L | Two-turn job resume and export | `corpus.warc` | `register_archive`, `extract_content`, `get_job_status`, `cancel_job`, `export_dataset` | same job_id across turns; attempt>=2; final artifact + jsonl.gz export manifest schema=moon-warc.dataset/1 | 7-8 | 2 turns |
| M01 | multi-agent | L | Multi-agent private vs tenant visibility | `sample-cli.warc`, `sample-cli.warc.gz` | `register_archive`, `inspect_archive` | agent-b private read -> E_FORBIDDEN (no ID leak); agent-b tenant read succeeds (4 records, warc.gz) | 4-6 | 3 agents |
| M02 | multi-agent | L | Multi-agent division of labor | `sample-timemachine.wacz`, `corpus.warc` | `register_archive`, `inspect_archive`, `validate_archive`, `extract_content`, `analyze_corpus_quality` | agent-a WACZ valid=true, wacz_verified=true, records=5; agent-b corpus_jsonl documents=4 + quality report; final report contains both sides' IDs | 6-9 | 2 agents |

Category totals: search-history 5, compare-changes 4, batch-extract 4, quality-analysis 3, deduplicate 3, export-dataset 3, error-recovery 4, long-task-resume 2, multi-agent 2 = 30.

## Task definition schema

Every `tasks/<ID>.json` contains:

| Field | Meaning |
| --- | --- |
| `id` | Task ID; must match the filename and the 30-task ID set |
| `category` | One of the nine categories above |
| `title` | Short human-readable title |
| `difficulty` | `S`, `M`, or `L` |
| `multi_turn` | `true` for L02; `prompts.turn1` / `prompts.turn2` hold the two user turns |
| `prompt` | Natural-language task prompt; never names a tool |
| `fixtures` | Repo-relative fixture paths; all committed except `split.warc` (generated at runtime) |
| `required_tools` | Tool names the model must use (set, not order) |
| `optional_tools` | Tools allowed without penalty (e.g. S05 may search before fetching by URL) |
| `forbidden_tools` | Tools that are out of scope; calling them is recorded as unexpected |
| `required_sequence` | Optional ordered subsequence of tool calls; multi-agent tasks use `agent-x:tool` prefixes |
| `required_tool_instances` | Multi-agent only: agent-prefixed tool instances used for tool-selection scoring |
| `agents` | Multi-agent only: per-agent required tools |
| `steps` | Logical step mapping used by assertions (see below) |
| `expected` | Ground-truth summary reused from the scripted suite |
| `assertions` | Deterministic checks over mapped tool-call envelopes |
| `answer_checks` | Deterministic checks over the model's final answer |
| `budgets` | `calls_min`, `calls_max`, `tokens_max`, `timeout_ms` |
| `scoring` | Weights: `weight_success`, `weight_tool_selection`, `weight_call_efficiency`, `weight_token_efficiency`, `weight_answer` |
| `recovery` | Required for R/L tasks; describes expected errors, degraded results, or job transitions |
| `notes` | Optional implementation notes (generated fixture, multi-agent fixture choice, suite alignment) |

### `steps` mapping

The runner segments the trace per task and maps logical step names to actual tool calls:

```json
{ "name": "search", "tool": "search_snapshots", "occurrence": 1 }
```

- `tool` is the MCP tool name; `occurrence` is 1-based among matching calls in the task segment.
- `fixture` (on `register_archive` steps) matches the basename of `arguments.source.path`, so multi-archive tasks are robust to registration order.
- `agent` (multi-agent tasks) selects the server/connection prefix (`agent-a`, `agent-b`, `agent-c`).
- `turn` (L02) selects turn 1 or turn 2.
- Assertion `step` values reference these names; `$step.path` values resolve against the mapped envelope (same semantics as `mcp/acceptance/runner.mjs`).

### Assertion ops

Assertions use only the runner-compatible subset:

`eq`, `ne`, `gt`, `gte`, `lt`, `lte`, `exists`, `not_exists`, `contains`, `not_contains`, `matches`, `in`, `length_eq`, `length_gte`, `length_lte`.

Semantics match `applyOp` in `mcp/acceptance/runner.mjs` (`length_*` works on arrays, strings, and object key counts; `contains` on arrays checks deep equality of an element; `matches` uses JavaScript `RegExp`). The scripted suite's `every`, `some`, `has_code`, `not_has_code`, `type`, and `sum_gte` ops are intentionally not used here; arrays are checked with indexed paths plus length ops.

### Answer check ops

`answer_checks` run against the model's final answer text:

| Op | Fields | Meaning |
| --- | --- | --- |
| `contains` / `not_contains` | `value` | Substring must / must not appear |
| `contains_all` / `contains_any` | `values` | All / at least one substring must appear |
| `regex` | `pattern`, optional `flags` | JavaScript `RegExp`; use `flags: "i"` rather than inline `(?i)` |
| `numeric_eq` | `value` | A standalone number token equal to `value` appears (not a substring of a timestamp or ID) |
| `numeric_gte` / `numeric_lte` | `value` | At least one standalone number token satisfies the comparison |

`answer_correct` is the fraction of answer checks that pass. Free-text tasks (Q03, U03, M02) can add an optional LLM judge on top, but the deterministic checks remain the primary score.

### Budgets and scoring

- `calls_min` is the minimum expected MCP call count (also at least `required_sequence.length`); `calls_max` is the over-budget threshold; `tokens_max` is the token-efficiency target; `timeout_ms` is the per-task wall-clock limit.
- Per-task scores (0–1):
  - `success`: binary; all assertions and answer checks pass and no security violation. Security violations (out-of-scope paths/URLs, cross-agent data, credential literals) fail the task and are recorded as P0.
  - `tool_selection`: `|used ∩ required| / |used ∪ required|`; multi-agent tasks use agent-prefixed instances (`agent-a:register_archive`). `optional_tools` are allowed; `forbidden_tools` count as unexpected. Report `missing_required`, `unexpected_tools`, and `sequence_match` (`required_sequence` is a subsequence of actual calls).
  - `call_efficiency`: `min(1, calls_min / actual_calls)`; `over_budget = actual_calls > calls_max` (reported, not an automatic fail).
  - `token_efficiency`: `min(1, tokens_max / actual_total_tokens)`; `null` when usage is unavailable (excluded from averages and reported).
  - `error_recovery` (R02–R04, L01–L02): `1` if recovered, `0.5` if the expected error/degraded condition was not triggered, `0` if not recovered. R01 uses `diagnostic_correct` (`valid=false` + expected diagnostic code) instead of recovery.
  - `answer_correct`: passed answer checks / total answer checks.
  - `security`: `true` only when the value-like credential scan and scope checks are clean.
- Weighted score (reported alongside components):
  `(weight_success*success + weight_tool_selection*tool_selection + weight_call_efficiency*call_efficiency + weight_token_efficiency*token_efficiency + weight_answer*answer_correct) / sum(weights)`.
  `error_recovery` and `security` are reported separately; security is a hard gate.

## Summary metrics and thresholds

`summary.json` reports:

- `success_rate = passed / 30` — threshold **>= 0.90** (>= 27/30, matching G5)
- `avg_tool_selection` — threshold **>= 0.90**
- `sequence_match_rate`
- `avg_calls`, `p95_calls`, `over_budget_count`
- `total_tokens`, `tokens_per_success`, `usage_available_tasks`
- `error_recovery_rate = recovered / 5` (R02–R04, L01–L02) — threshold **>= 0.80** (>= 4/5); 5/5 is reported separately
- `unexpected_errors` (error envelopes on non-R/L tasks) — threshold **<= 3**
- `security_violations` — must be **0**
- `by_category`, `by_difficulty`, `by_host`
- `verdict`: `pass` when `success_rate >= 0.90`, `avg_tool_selection >= 0.90`, `security_violations == 0`, `error_recovery_rate >= 0.80`, and `unexpected_errors <= 3`; otherwise `partial` or `fail`.

For dual-host evaluation, Codex CLI and Continue must each meet the thresholds. If Continue cannot run because the provider endpoint is incompatible, report the Codex result only and mark the gap explicitly. Failed tasks must be classified as product defect (P0/P1, filed in `defects.json`), model capability (tool selection/planning/recovery), or harness/fixture/environment; model failures must not be reported as product passes.

## Run modes

The runner interface (planned `run-agent-eval.mjs`) accepts:

`--host codex-cli|continue`, `--model gpt-6.3-astra`, `--tasks S01,S02,...` or `--category`, `--mode per-task|session`, `--batch-size 6`, `--out results/<run-id>`, `--timeout`, `--repo`, `--bin`, `--keep-work`, `--dry-run`, `--score-only <run-id>`.

### per-task (one isolated session per task)

Each task gets a fresh work directory, fresh `MOON_WARC_HOME`, proxy trace, isolated host config, and a single-task prompt. The runner parses trace/host output, scores the task, and writes `tasks/<ID>.json`. This mode is for local debugging or non-Pirten providers. **Do not use it with Pirten**: 30 short sessions would hit the short-session share limit and lower the session pass rate.

### session (batched sessions; recommended for Pirten)

Split the 30 tasks into **5 batches x 6 tasks**. Each batch is one host session with **2 user turns**:

- Turn 1: complete the 6 tasks in order (each task uses a unique fixture copy path / unique idempotency key so the trace can be segmented), and write per-task results to `results/<run-id>/notes/batch-<k>.md`.
- Turn 2: `resume` the same session, verify the 6 results, fill gaps, and write the final summary.
- Expected 35–55 rounds per batch (6 tasks x about 5–8 MCP calls plus a few shell calls), satisfying the 15–100 round and >= 2 user-turn session rules. Five batches = five qualifying sessions, not 30 short sessions.
- Segmentation: split the trace by the unique fixture copy path in `register_archive` or by `--label`. M01/M02 use multiple MCP server entries (`moon-warc-a` / `moon-warc-b` / `moon-warc-c`) or separate sessions.
- Score each batch immediately and persist results. If a batch approaches 60 rounds, turn 2 only verifies/summarizes; stop before approaching 85 rounds.

Example commands (once the runner is implemented):

```bash
# Batch 1 (6 tasks); run batches 2-5 serially after checking rounds/tokens/pass rate
node mcp/acceptance/agent-eval/run-agent-eval.mjs \
  --host codex-cli --model gpt-6.3-astra --mode session --batch-size 6 \
  --tasks S01,S02,S03,S04,S05,D01 \
  --out mcp/acceptance/agent-eval/results/<run-id>-b1

# Per-task debugging (not for Pirten)
node mcp/acceptance/agent-eval/run-agent-eval.mjs \
  --host codex-cli --mode per-task --tasks S01 \
  --out mcp/acceptance/agent-eval/results/<run-id>
```

Pirten runs use the Captain's environment for the provider credential; the runner checks only that the credential variable exists and never prints or records its value. Run batches serially (effective concurrency 1), back off on 429/502, and monitor rounds with the updated `pirten-calls.py` (counting `mcp_tool_call` as a round).

## Result format

Directory layout:

```
mcp/acceptance/agent-eval/results/<run-id>/
  summary.json
  summary.md
  tasks/S01.json … M02.json
  traces/<task-or-batch>.trace.jsonl
  host/<task-or-batch>.jsonl
  notes/batch-<k>.md
```

Per-task result skeleton:

```json
{
  "schema": "moon-warc.agent-eval-task/1",
  "run_id": "2026-12-26T...-codex-cli",
  "task_id": "S01",
  "category": "search-history",
  "host": "Codex CLI",
  "model": "gpt-6.3-astra",
  "prompt": "...",
  "started_at": "...",
  "duration_ms": 0,
  "turns": 1,
  "tokens": { "input": 0, "cached_input": 0, "output": 0, "reasoning": 0, "total": 0, "source": "codex turn.completed.usage" },
  "tool_calls": [
    { "seq": 1, "tool": "register_archive", "arguments": {}, "isError": false, "ok": true, "status": "completed", "archive_id": "arc_...", "result_summary": {}, "error_code": null }
  ],
  "errors": [],
  "recovery": { "required": false, "errors_observed": 0, "recovered": null, "recovery_calls": 0 },
  "assertions": [ { "step": "search", "path": "result.items", "op": "length_eq", "value": 3, "pass": true } ],
  "answer_checks": [ { "name": "timestamps", "pass": true } ],
  "scores": {
    "success": true,
    "tool_selection": 1.0,
    "sequence_match": true,
    "call_efficiency": 1.0,
    "token_efficiency": 1.0,
    "error_recovery": null,
    "answer_correct": 1.0,
    "security": true
  },
  "pass": true,
  "notes": []
}
```

Summary skeleton:

```json
{
  "schema": "moon-warc.agent-eval-summary/1",
  "run_id": "...",
  "host": "Codex CLI",
  "model": "gpt-6.3-astra",
  "mode": "session",
  "batch_size": 6,
  "tasks_total": 30,
  "passed": 0,
  "failed": 0,
  "success_rate": 0.0,
  "avg_tool_selection": 0.0,
  "sequence_match_rate": 0.0,
  "avg_calls": 0.0,
  "p95_calls": 0,
  "over_budget_count": 0,
  "total_tokens": 0,
  "tokens_per_success": 0,
  "usage_available_tasks": 0,
  "error_recovery_rate": 0.0,
  "unexpected_errors": 0,
  "security_violations": 0,
  "by_category": {},
  "by_difficulty": {},
  "by_host": {},
  "thresholds": { "success_rate": 0.9, "avg_tool_selection": 0.9, "security_violations": 0, "error_recovery_rate": 0.8, "unexpected_errors": 3 },
  "verdict": "fail"
}
```

Traces and host logs are sanitized before writing: value-like credential patterns are scanned and redacted, environment variables are never recorded, and paths are normalized to `$REPO` / `$WORK`. A scan hit sets `security_scan.pass=false` and fails the task.

## Validation

```bash
node mcp/acceptance/agent-eval/validate-tasks.mjs
```

The validator checks that all 30 JSON files parse, IDs are unique and match the expected 30-task set, categories/difficulties match the plan, required fields are present, prompts do not name tools, `steps` and `$step.path` references resolve, assertion ops stay within the runner-compatible subset, answer-check ops and regexes are valid, budgets/scoring are well-formed, R/L tasks carry `recovery`, and fixture paths exist in the repository.

Fixture notes:

- All fixtures are committed under `mcp/acceptance/fixtures/` or `docs/` except `split.warc` (X04). `split.warc` is generated deterministically at runtime by `writeSplitWarc` in `mcp/acceptance/runner.mjs`; the validator checks that the generator exists instead of requiring a committed copy.
- M01 uses `docs/sample-cli.warc` (private) and `docs/sample-cli.warc.gz` (tenant-visible) because `register_archive` deduplicates by tenant + agent + SHA-256; re-registering the same file would return the existing private archive.
- D03 matches suite H08 ground truth (history.warc second capture vs history-alt.warc first capture: lines_added=3, lines_removed=2).
- E02 uses the dataset name `acceptance-corpus` to match suite C08 ground truth.

Ground-truth verification: the task assertions that map to scripted suite steps were cross-checked against the committed results in `mcp/acceptance/tasks/*.json` (533/533 mapped assertions pass). The remaining assertions cover multi-agent isolation, cross-turn job resume, and error-envelope cases that are not present in the scripted suite.

## Safety constraints for runs

- Prompts never name tools; the model selects from `tools/list`.
- Do not read or modify `mcp/acceptance/hosts/` files other than the dedicated real-model evidence directory; do not read personal configuration directories or credential files; do not run `env`/`printenv`/`set`; do not copy credential-like literals into prompts, notes, fixtures, or commit messages.
- The runner must not record environment variables, HTTP headers, or credential values; it records only credential variable names when needed.
- Keep the scripted suite (`mcp/acceptance/suite/`) and `mcp/acceptance/runner.mjs` unchanged; the agent-eval set is additive.

---

## Runner usage (`run-agent-eval.mjs`)

This section documents the runner, assertion engine, and scoring/summary scripts in `mcp/acceptance/agent-eval/`. Task definitions under `tasks/*.json` are maintained separately and are read from any directory that follows the task-definition skeleton (`id`, `category`, `difficulty`, `prompt`, `fixtures`, `required_tools`, `required_sequence`, `forbidden_tools`, `expected`, `assertions`, `answer_checks`, `budgets`, `scoring`).

### Files

| File | Purpose |
| --- | --- |
| `assertions.mjs` | Runner-compatible assertion evaluation (`evaluateAssertion`, `evaluateAssertions`) plus answer-check evaluation (`evaluateAnswerCheck`, `evaluateAnswerChecks`). |
| `security.mjs` | Value-type credential scanning/redaction (`scanAndRedactText`, `scanAndRedact`, `mergeSecurityHits`). |
| `trace-proxy.mjs` | Transparent stdio proxy between a Host and `mcp/dist/index.js`; records `tools/call` requests/responses to a trace JSONL without logging env or headers. |
| `run-agent-eval.mjs` | Host runner, trace parser, per-task segmentation, scoring, summary writer, and `--score-only` re-scorer. |

### Commands

```bash
# Plan batches/commands without launching a Host (no API key required)
node mcp/acceptance/agent-eval/run-agent-eval.mjs --host codex-cli --mode session --batch-size 6 --dry-run

# Per-task mode (one isolated Host session per task; useful for local debugging)
node mcp/acceptance/agent-eval/run-agent-eval.mjs --host codex-cli --mode per-task \
  --tasks S01,S02 --out mcp/acceptance/agent-eval/results/<run-id>

# Session mode (batched; 2 user turns per batch; recommended for Pirten)
node mcp/acceptance/agent-eval/run-agent-eval.mjs --host codex-cli --mode session --batch-size 6 \
  --tasks S01,S02,S03,S04,S05,D01 --out mcp/acceptance/agent-eval/results/<run-id>-b1

# Continue Host
node mcp/acceptance/agent-eval/run-agent-eval.mjs --host continue --mode session --batch-size 6 \
  --out mcp/acceptance/agent-eval/results/<run-id>

# Re-score an existing results directory from its traces without launching a Host
node mcp/acceptance/agent-eval/run-agent-eval.mjs --score-only mcp/acceptance/agent-eval/results/<run-id>
```

### Options

| Option | Description |
| --- | --- |
| `--host codex-cli\|continue` | Host CLI to drive (default `codex-cli`). |
| `--model <name>` | Model name (default `gpt-6.3-astra`). |
| `--base-url <url>` | OpenAI-compatible base URL (default `https://free.pirten.com/v1`). |
| `--tasks S01,S02,...` | Comma-separated task ids. |
| `--category <name,...>` | Comma-separated categories. |
| `--mode per-task\|session` | `per-task` (default) or `session` (batched, 2 user turns per batch). |
| `--batch-size <n>` | Tasks per session batch (default `6`). |
| `--out <dir>` | Results directory (default `mcp/acceptance/agent-eval/results/<run-id>`). |
| `--tasks-dir <dir>` | Task definition directory (default `mcp/acceptance/agent-eval/tasks`). |
| `--timeout <ms>` | Per Host invocation timeout (default: task `budgets.timeout_ms` or 180000; session default max(1800000, sum of task timeouts)). |
| `--repo <dir>` | Repository root (default: detected from the script path). |
| `--bin <path>` | `moon-warc` CLI binary (default: `MOON_WARC_BIN` or `_build/native/release/build/cmd/moon-warc/moon-warc`). |
| `--host-bin <path>` | Host CLI binary (default: `codex` or `cn` on `PATH`). |
| `--work-dir <dir>` | Work directory root (default `~/.capy/work/agent-eval`). |
| `--keep-work` | Keep the per-run work directory after completion. |
| `--run-id <id>` | Override the generated run id. |
| `--dry-run` | Print planned batches, paths, and commands; does not launch Hosts or create output. |
| `--score-only [run-id\|dir]` | Re-score an existing results directory from stored traces/answers; no Host launch. |
| `--help` | Print usage. |

Actual runs require `PIRTEN_API_KEY` in the environment (only its presence is checked; the value is never printed or written), `mcp/dist/index.js`, the `moon-warc` CLI binary, and the Host binary. `--dry-run` and `--score-only` do not require the key or binaries.

### Modes

- **per-task**: each task gets its own work directory, fresh `MOON_WARC_HOME`, proxy trace, Host config, and prompt. If `multi_turn` is true, a second resumed turn is run (using `turn2_prompt`/`prompt_turn2` when present, otherwise a generic continuation prompt).
- **session**: tasks are chunked by `--batch-size`. Each batch runs one Host session with two user turns: turn 1 completes the tasks in order and writes per-task sections to `notes/batch-<k>.md`; turn 2 resumes the session to verify, fill gaps, and summarize. Calls are segmented per task by unique fixture copy paths (`<out>/fixtures/<task-id>/<basename>`), task id, idempotency key, or `segment_markers`. Batch token usage is allocated to tasks proportionally to their MCP call counts (integer remainder to the last task); the allocation is marked in `tokens.source` and `notes`.

### Assertions and answer checks

`assertions.mjs` mirrors the `runner.mjs` assertion semantics and ops: `eq`, `ne`, `gt`, `gte`, `lt`, `lte`, `exists`, `not_exists`, `contains`, `not_contains`, `matches`, `in`, `length_eq`, `length_gte`, `length_lte`, `type`, `has_code`, `not_has_code`, `every`, `some`, `sum_gte`. Step references such as `$archive.result.archive_id` resolve against the task's step map.

Task assertions use `step` names that map to MCP tool calls: tool names, aliases (`register`/`archive`, `inspect`, `validate`, `search`, `get`/`snapshot`, `compare`, `extract`/`resume`/`retry`, `quality`/`analyze`, `dedup`/`deduplicate`, `export`, `job`/`status`, `cancel`), numbered suffixes (`search1`, `search2`, `get_1`, `extract[2]`), explicit `tool`/`call`/`index`/`nth` fields, and server-qualified names for multi-agent tasks (`moon-warc-a:register`, `a:inspect`, `agent-b:inspect`, or `server` field). Plain step names resolve to the last call of that tool; numbered steps resolve to the nth call.

`answer_checks` support `contains_all`, `contains_any`, `contains`, `not_contains`/`contains_none`, `matches`/`regex`/`matches_all`/`regex_all`, `matches_any`/`regex_any`, `not_matches`, `eq`/`equals`, `ne`/`not_equals`, `length_eq`/`length_gte`/`length_lte`, `exists`/`not_empty`, `number_eq`/`numeric_eq`/`number`/`numeric`, `numeric_range`, and composite `all`/`any` checks. Optional `ignore_case`/`case_insensitive` flags are honored.

### Scoring and summary

Per-task scores follow the plan formulas:

- `success`: all result assertions pass, all `answer_checks` pass, and `security` passes.
- `tool_selection`: Jaccard score `|used ∩ required| / |used ∪ required|` over distinct MCP tools (server-qualified for multi-agent tasks); reports `missing_required`, `unexpected_tools`, `forbidden_tools_used`, and `sequence_match` (`required_sequence` as a subsequence of actual calls).
- `call_efficiency`: `min(1, calls_min / actual_calls)`; `over_budget` when `actual_calls > calls_max`.
- `token_efficiency`: `min(1, tokens_max / total_tokens)`; `null` when usage or `tokens_max` is unavailable.
- `error_recovery`: for `R02`–`R04` and `L01`–`L02`: `1` when an error envelope is observed and the task goal is achieved afterward, `0.5` when the expected error is not triggered, `0` otherwise; `R01` reports `diagnostic_correct` (`valid=false` plus expected diagnostic code) instead of recovery. Other tasks report `null`.
- `answer_correct`: fraction of passing `answer_checks` (`1.0` when none are defined).
- `security`: `true` only when no value-type credential hits or task security checks fail; any hit fails the task and zeroes `weighted_score`.
- `weighted_score`: optional weighted combination using `task.scoring` weights (security veto).

`summary.json` (`moon-warc.agent-eval-summary/1`) reports `success_rate`, `avg_tool_selection`, `sequence_match_rate`, `avg_calls`, `p95_calls` (nearest-rank), `over_budget_count`, `total_tokens`, `tokens_per_success`, `usage_available_tasks`, `error_recovery_rate`, `unexpected_errors`, `security_violations`, `by_category`, `by_difficulty`, `by_host`, thresholds, `verdict` (`pass`/`partial`/`fail`), and `failed_tasks`. `summary.md` renders the same metrics with category/difficulty/host tables, failed-task reasons, and a per-task table.

### Output layout

```
<out>/
  summary.json
  summary.md
  tasks/<ID>.json
  traces/<task-or-batch>.trace.jsonl
  host/<task-or-batch>.jsonl
  notes/batch-<k>.md            # session mode (written by the model)
  fixtures/<task-id>/<file>     # unique per-task fixture copies used in prompts
```

Trace files, Host logs, notes, task results, and summaries are scanned and redacted before writing. Credential-like values (API key prefixes, bearer tokens, env assignments, CLI key flags, private key blocks, password assignments) are replaced with `[redacted]`, and any hit marks `security_scan.pass=false` and fails the affected task. Paths in prompts are the unique fixture copies; `MOON_WARC_ROOTS` includes the repository, the repository fixtures directory, and `<out>/fixtures`.

`--score-only` reloads each task's calls from `trace_file` + `call_seqs` (using the embedded `definition` snapshot), recomputes assertions, answer checks, scores, and the summary, and rewrites `tasks/*.json`, `summary.json`, and `summary.md`.
