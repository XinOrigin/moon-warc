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
