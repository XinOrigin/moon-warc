# MCP v0.9 Acceptance Report (G18)

- Generated: 2026-12-25T11:04:34.337Z
- Generator: [mcp/scripts/acceptance-report.mjs](../scripts/acceptance-report.mjs)
- Repository commit at generation: `1a3662e0eabff6dae6636d357fb851e45d9875f7` (`1a3662e`)
- Contract: [docs/mcp/acceptance-metrics.md](../../docs/mcp/acceptance-metrics.md) §1 (G1–G18)
- Layout: `summary.md` (this G18 report); runner stdio task summary [stdio-summary.md](stdio-summary.md); stdio raw summary [summary.json](summary.json); HTTP runner summary [http/summary.md](http/summary.md) / [http/summary.json](http/summary.json)
- **Release verdict: NOT READY** — 11/16 blocking gates passed; failed: G8, G9, G11, G12; blocked_external: G2; target gates 2/2 met

## Gate summary

| Gate | Metric | Target | Type | Status | Evidence | Result |
| --- | --- | --- | --- | --- | --- | --- |
| G1 | Transports | stdio + Streamable HTTP both pass | Blocking | passed | [transports.json](transports.json), [summary.json](summary.json), [http/summary.json](http/summary.json), [tools.json](tools.json) | stdio 30/30, HTTP 30/30; protocol 2026-07-28 → 2025-11-25 (expected 2025-11-25); 12 tools; Inspector stdio+HTTP passed; npm test 111/111 |
| G2 | MCP hosts | ≥ 2 independent hosts complete a workflow | Blocking | blocked_external | [hosts.json](hosts.json) | independent hosts verified 0/2; validators pass but do not count; blocked_external |
| G3 | Tools | 12/12 tools registered, schema-valid, callable | Blocking | passed | [tools.json](tools.json), [transports.json](transports.json) | 12/12 registered; schemas/annotations/input/callable valid; Inspector stdio passed, HTTP passed (0 errors, 46 warnings) |
| G4 | Workflows | 3/3 workflows end-to-end | Blocking | passed | [workflows.json](workflows.json), [summary.json](summary.json), [http/summary.json](http/summary.json) | 3/3 workflows passed (Archive Audit 10/10, Archive-to-Corpus 10/10, Historical Change Analysis 10/10) |
| G5 | Task success | ≥ 27/30 (≥ 90%) per transport | Blocking | passed | [summary.json](summary.json), [stdio-summary.md](stdio-summary.md), [http/summary.json](http/summary.json), [http/summary.md](http/summary.md), [tasks/](tasks), [http/tasks/](http/tasks) | stdio 30/30 (100%), HTTP 30/30 (100%); threshold ≥ 27/30 per transport |
| G6 | Multi-agent isolation | 3 agents isolated (local + HTTP) | Blocking | passed | [security.json](security.json) | 2/2 3-agent isolation tests pass (HTTP + local shared/separate home); scope/tenant tests pass |
| G7 | P0/P1 defects | 0 open P0/P1 | Blocking | passed | [defects.json](defects.json) | 44 triaged; fixed 35; open P0 0, open P1 0, open P2 9 (2 accepted, 7 unresolved); caveat: gate evidence lists open P1 D1, D2, D3 |
| G8 | Provenance | 100% of tool results and artifacts | Blocking | failed | [provenance.json](provenance.json) | status fail; checks 2/5 (3 failed); tests 22/25 (3 todo_failed); artifact_archive_link_mismatches 5 |
| G9 | Security tests | 100% pass | Blocking | failed | [security.json](security.json) | status fail; checks 8/11 (3 failed); threat rows 10/12; tests 48/51 (3 todo_failed) |
| G10 | Idempotency / duplicate execution | 100% pass | Blocking | passed | [idempotency.json](idempotency.json) | status pass; tests 19/19; checks 4/4; scenarios 10/10 |
| G11 | Resource budgets | 100% enforced | Blocking | failed | [budgets.json](budgets.json) | status fail; checks 6/14 (8 failed); limits 41/46 (4 failed, 1 n/a) |
| G12 | Error taxonomy | All 24 codes mapped; ≥ 20 exercised | Blocking | failed | [errors.json](errors.json) | status fail; checks 6/9 (3 failed); codes mapped 24/24, exercised 24/24; target_met true |
| G13 | Core regression | MoonBit gates green | Blocking | passed | [core-regression.json](core-regression.json) | 9/9 gates passed; moon test 732/732 wasm/js/native, 688/688 wasm-gc; interop 24/24; docs/bench/notice/package gates pass |
| G14 | Docs / CI | CI 4/4 green on the release PR; docs gates pass | Blocking | passed | [ci.json](ci.json), [core-regression.json](core-regression.json) | run 51764532846 (PR #79, head d448da3) success: 5/5 jobs success; docs gates pass |
| G15 | Retention / GC | 100% pass | Blocking | passed | [retention.json](retention.json) | status pass; tests 15/15; checks 4/4; retention classes 3/3; reaper steps 9/9 |
| G16 | Sync latency (target) | p95 within per-tool targets (20 runs) | Target | target_met | [latency.json](latency.json) | 6/6 tools within p95 targets; max p95 12.23 ms; AMD EPYC 9K65 192-Core Processor, 8 cores |
| G17 | Job throughput (target) | ≥ 1 job / 10 s; 31.5 MB CC excerpt index ≤ 30 s | Target | target_met | [throughput.json](throughput.json) | 5/5 jobs in 774.27 ms (64.58 jobs/10 s); large index 812.74 ms MCP cold search / 659.84 ms CLI (target ≤ 30000 ms) |
| G18 | Acceptance report | Complete, reproducible report | Blocking | passed | [summary.md](summary.md), [mcp/scripts/acceptance-report.mjs](../scripts/acceptance-report.mjs) | report generated from 17/17 evidence files; includes gate table G1–G18, versions, commit, commands, defects, known gaps, raw JSON links |

Status legend: `passed` / `failed` / `blocked_external` / `missing` for blocking gates; `target_met` / `target_missed` for target gates (G16, G17).

## Versions and environment

| Component | Version / value | Source |
| --- | --- | --- |
| MoonBit toolchain | moon 0.1.20261218 (6ec65ea 2026-12-18) ~/.moon/bin/moon; moonc v1.0.0-rc3+59b6157b9 (2026-12-22) ~/.moon/bin/moonc; moonrun 0.1.20261218 (6ec65ea 2026-12-18) ~/.moon/bin/moonrun | core-regression.json toolchain.moon |
| moon-warc CLI | 0.9.0 (acceptance summaries); 0.8.8 (earlier evidence) | acceptance summaries / evidence environment |
| Node.js | v24.24.0 | evidence JSONs |
| npm | 11.21.3 | G8–G12/G15 evidence environment |
| @modelcontextprotocol/sdk | 1.32.3 | transports.json |
| MCP Inspector | 2.20.0 | transports.json |
| MCP protocol | requested 2026-07-28, negotiated 2025-11-25, expected 2025-11-25 | transports.json |
| Python | 3.12.3 | core-regression.json |
| OS / platform | linux 5.4.241-1-tlinux4-0025.20 x64 | core-regression.json / gate evidence |
| Reference machine | AMD EPYC 9K65 192-Core Processor, 8 cores, 16.0 GiB, linux 5.4.241-1-tlinux4-0025.20 | latency.json / throughput.json |
| Generator runtime | Node v24.24.0, linux x64 | acceptance-report.mjs |

## Evidence provenance

| Evidence file | Gate(s) | Generated at | Recorded commit | Parse status |
| --- | --- | --- | --- | --- |
| [transports.json](transports.json) | G1 | 2026-12-25T09:14:13.744Z | a1ed1d3 | parsed |
| [hosts.json](hosts.json) | G2 | 2026-12-25T09:25:29.956Z | cf6be0f | parsed |
| [tools.json](tools.json) | G3 | 2026-12-25T09:14:13.744Z | a1ed1d3 | parsed |
| [workflows.json](workflows.json) | G4 | n/a (rollup) | n/a | parsed |
| [summary.json](summary.json) | G5 (stdio) | 2026-12-25T10:09:33.870Z | 39539c0 | parsed |
| [http/summary.json](http/summary.json) | G5 (HTTP) | 2026-12-25T10:09:50.418Z | 39539c0 | parsed |
| [security.json](security.json) | G6, G9 | 2026-12-25T10:13:12.624Z | ae97faa582d1 | parsed |
| [defects.json](defects.json) | G7 | 2026-12-25T10:12:00.000Z | 39539c0 | parsed |
| [provenance.json](provenance.json) | G8 | 2026-12-25T10:13:12.624Z | ae97faa582d1 | parsed |
| [idempotency.json](idempotency.json) | G10 | 2026-12-25T10:13:12.624Z | ae97faa582d1 | parsed |
| [budgets.json](budgets.json) | G11 | 2026-12-25T10:13:12.624Z | ae97faa582d1 | parsed |
| [errors.json](errors.json) | G12 | 2026-12-25T10:13:12.624Z | ae97faa582d1 | parsed |
| [core-regression.json](core-regression.json) | G13 | 2026-12-25T10:11:00.116Z | 39539c0 | parsed |
| [ci.json](ci.json) | G14 | 2026-12-25T09:48:04.043Z | d448da3 (PR #79) | parsed |
| [retention.json](retention.json) | G15 | 2026-12-25T10:13:12.624Z | ae97faa582d1 | parsed |
| [latency.json](latency.json) | G16 | 2026-12-25T09:25:24.967Z | cf6be0f | parsed |
| [throughput.json](throughput.json) | G17 | 2026-12-25T09:25:28.556Z | cf6be0f | parsed |

## Gate details

### G1 — Transports

- Protocol: requested `2026-07-28`, negotiated `2025-11-25`, expected `2025-11-25`
- Tools: 12/12; SDK `1.32.3`; Inspector `2.20.0`
- Server commit recorded: `a1ed1d3`; CLI `0.8.8`; Node `v24.24.0`

| Check | stdio | HTTP |
| --- | --- | --- |
| inspector_tools_list | passed | passed |
| tools_list_schemas | passed | passed |
| initialize_protocol | passed | passed |
| tool_call_round_trip | passed | passed |
| error_envelope | passed | passed |
| auth_missing_invalid_token_401 | n/a | passed |
| host_origin_checks | n/a | passed |
| stateless_mode | n/a | passed |
| mcp_session_id_not_auth | n/a | passed |

| Transport | Status | Tasks | Protocol negotiated | Tools available | Missing tools |
| --- | --- | --- | --- | --- | --- |
| stdio | passed | 30/30 (failed 0, pending 0) | 2025-11-25 | 12/12 | none |
| http | passed | 30/30 (failed 0, pending 0) | 2025-11-25 | 12/12 | none |

Verification runs recorded in `transports.json`:

- `cd mcp && npm test`: 111/111 passed, 0 failed
- `cd mcp && npm run test:inspector`: passed (tools/list + 6 tool calls + 1 error case)
- Inspector HTTP `tools/list --strict`: passed (12 tools, 0 errors, 46 warnings)
- stdio rerun: 30 passed, 0 failed, 0 pending (committed stdio evidence under mcp/acceptance/ left untouched)

### G2 — MCP hosts

- Requirement: ≥ 2 independent hosts from: Claude Desktop, Claude Code, Cursor, VS Code Copilot, Codex CLI, Cline, Continue
- Independent hosts verified: **0**; detected hosts: none
- Gate status: `blocked_external`; gate pass: `false`

| Host | Detected |
| --- | --- |
| Claude Desktop | no |
| Claude Code | no |
| Cursor | no |
| VS Code Copilot | no |
| Codex CLI | no |
| Cline | no |
| Continue | no |

Local validators (protocol-level checks; do not count toward G2):

| Validator | Pass | Workflow completed | Counts toward G2 |
| --- | --- | --- | --- |
| raw-jsonrpc-stdio-client (no SDK; hand-written JSON-RPC 2.0) | yes | yes | no |
| official-sdk-client (@modelcontextprotocol/sdk 1.32.3) | yes | yes | no |

Recorded notes in `hosts.json`:

- No independent MCP host from the G2 list is installed on this device; G2 is external/blocked and is not claimed as passed.
- Raw JSON-RPC 2.0 and official @modelcontextprotocol/sdk client runs complete the Archive Audit workflow (register_archive -> inspect_archive -> validate_archive) against the v0.9 server; they are protocol-level validators only.
- Two independent hosts (e.g. Claude Code + Codex CLI, or Cursor + VS Code Copilot) must run a workflow on a machine where they are installed to satisfy G2.

### G3 — Tools

- Registered: 12/12; missing: none
- `tools/list` identical across stdio and HTTP: yes

| Validation | Result |
| --- | --- |
| all_tools_registered | pass |
| all_schemas_valid | pass |
| all_annotations_match_contract | pass |
| all_input_schemas_match_contract | pass |
| all_tools_callable | pass |

| Inspector run | Status | Detail |
| --- | --- | --- |
| stdio | passed | tools/list + 6 tool calls + 1 error case |
| HTTP | passed | 12 tools, 0 errors, 46 warnings — 0 error-severity schema portability findings; 46 warnings are non-blocking portability suggestions (nullable type arrays, bare additionalProperties:true). |

Tools: `analyze_corpus_quality`, `cancel_job`, `compare_snapshots`, `deduplicate_corpus`, `export_dataset`, `extract_content`, `get_job_status`, `get_snapshot`, `inspect_archive`, `register_archive`, `search_snapshots`, `validate_archive`

### G4 — Workflows

| Workflow | Status | Passed | Failed | Pending | Total | Tools | Fixtures |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Archive Audit | passed | 10 | 0 | 0 | 10 | 4 | docs/sample-cli.warc.gz, docs/sample-timemachine.wacz, docs/sample-cli.warc, mcp/acceptance/fixtures/invalid.warc, mcp/acceptance/fixtures/quirks.warc, mcp/acceptance/fixtures/truncated.warc, fixtures/interop/internetarchive/ia-blackbook-excerpt.warc.gz, generated:large.warc.gz |
| Archive-to-Corpus | passed | 10 | 0 | 0 | 10 | 7 | mcp/acceptance/fixtures/corpus.warc |
| Historical Change Analysis | passed | 10 | 0 | 0 | 10 | 4 | mcp/acceptance/fixtures/history.warc, mcp/acceptance/fixtures/history-alt.warc, generated:big.warc |

### G5 — Task success

| Transport | Passed | Failed | Pending | Total | Success rate | Server commit | CLI | Generated at |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| stdio | 30 | 0 | 0 | 30 | 30/30 (100%) | 39539c0 | 0.9.0 | 2026-12-25T10:09:33.870Z |
| http | 30 | 0 | 0 | 30 | 30/30 (100%) | 39539c0 | 0.9.0 | 2026-12-25T10:09:50.418Z |

| Workflow | stdio | HTTP |
| --- | --- | --- |
| archive-audit | 10/10 (failed 0, pending 0) | 10/10 (failed 0, pending 0) |
| archive-to-corpus | 10/10 (failed 0, pending 0) | 10/10 (failed 0, pending 0) |
| historical-change-analysis | 10/10 (failed 0, pending 0) | 10/10 (failed 0, pending 0) |

HTTP adaptations:

- register_archive path sources adapted to HTTPS fixture server (https://127.0.0.1:34889) via MOON_WARC_TEST_ALLOW_ORIGIN and NODE_EXTRA_CA_CERTS

Runner task summaries: [stdio-summary.md](stdio-summary.md) (stdio), [http/summary.md](http/summary.md) (HTTP); raw task results: [tasks/](tasks), [http/tasks/](http/tasks).

### G6 — Multi-agent isolation

- Derived from the isolation tests recorded in `security.json` (no standalone `isolation.json` exists in the evidence set).

| Isolation test | Status |
| --- | --- |
| 3-agent HTTP isolation: cross-agent E_FORBIDDEN, cross-tenant E_NOT_FOUND, audit denials, no cross-agent reads or mutations | pass |
| 3-agent local shared-home isolation and separate-home filesystem isolation | pass |

Related scope/tenant enforcement tests:

| Test | Status |
| --- | --- |
| read-only scopes deny register/validate with E_FORBIDDEN and audit the denial | pass |
| read-only tools audit E_FORBIDDEN denials | pass |
| private archive access denial is audited for read tools | pass |
| scopes are enforced per tool over HTTP and denials are audited | pass |
| rate limits return 429 with Retry-After and audit denials | pass |
| register_archive assigns distinct arc_<ULID> IDs for identical bytes across tenants and agents | pass |

### G7 — P0/P1 defects

- Requirement: 0 open P0/P1
- Triaged: 44 total (P0 1, P1 18, P2 25); fixed 35; open P0 0, open P1 0, open P2 9 (2 accepted, 7 unresolved)
- Gate status: `passed`; gate pass: `true`

Open / accepted defects in `defects.json`:

| ID | Severity | Status | Component | Title |
| --- | --- | --- | --- | --- |
| D-035 | P2 | open | mcp/scripts | error-matrix.mjs and exit-probe.mjs still target the old two-tool contract and are not in CI |
| D-036 | P2 | open | docs/mcp | tools.md DeduplicateResult examples use sha256: prefix for content_sha256 while CLI emits bare lowercase hex |
| D-037 | P2 | open | docs/mcp | Multi-member WACZ logical coordinate domain (virtual concatenation across members) is not explicitly documented in job-artifact-model.md §2 |
| D-038 | P2 | accepted | mcp/schema | Unknown identity fields (tenant_id/agent_id) are rejected by SDK schema validation as JSON-RPC -32602 rather than an E_INVALID_ARGUMENT envelope |
| D-039 | P2 | accepted | mcp/schema | tools/list JSON Schema does not emit top-level oneOf for get_snapshot/analyze_corpus_quality or maxProperties for register_archive.metadata |
| D-041 | P2 | open | corpus | MOON-101 P2s: corpus_eval profile fallback silently accepts typos; thresholds tuned in-sample; CORPUS_EVAL.md baseline stale; emit_text/emit_view near-duplicate; heuristic edge cases |
| D-042 | P2 | open | perf | MOON-102 P2s: recs_gz_indexed fast path trusts caller records; eq_ci ASCII-only; eager CRC table; no targeted unit tests for new perf branches |
| D-043 | P2 | open | mcp/schema | Timestamp result schema is z.string() rather than 4-17 digit regex; malformed WARC raw_date fallback |
| D-044 | P2 | open | mcp | MOON-91 P2-C nits: compare_snapshots denial audit records only left.archive_id; registerToolsOnServer monkey-patches SDK private _requestHandlers; myersDiff fallback lacks diff_mode label |

**Cross-evidence discrepancy:** gate evidence JSONs list 3 open P0/P1 defect(s) not present in `defects.json`: D1 (P1), D2 (P1), D3 (P1). See the Defects section.

### G8 — Provenance

- Status: `fail`; target: 100% of tool results and artifacts
- Checks: 2/5 passed (3 failed); tests: 22/25 passed (3 todo_failed)
- Audited: 12 tools, 15 envelopes, 7 artifacts (7 sidecars matched), 4 export records; audit_failures 0; artifact_archive_link_mismatches 5

| Check | Status | Detail |
| --- | --- | --- |
| G8.1 | pass | 12 tools, 7 artifacts, 4 export records audited |
| G8.2 | pass | register, validate, and extract replays set idempotency_replayed and preserve inputs_hash |
| G8.3 | fail | Expected values to be strictly equal:; ; true !== false; |
| G8.4 | fail | schema validation error must include structuredContent |
| G8.5 | fail | corpus_quality_report art_06HASC26VS10Y5HKT68YQN1T1R archive_id link; + actual - expected; ; + undefined; - 'arc_06HASC25D529JZ98M3H3T1RWDR'; |

| Open defect | Severity | Status | Title |
| --- | --- | --- | --- |
| D1 | P1 | open | Schema validation errors bypass the error envelope and provenance |
| D2 | P1 | open | Idempotent replay provenance is inconsistent for job-capable tools |
| D12 | P2 | open | Artifact sidecar provenance omits archive_id while the artifacts row links archive_id |

### G9 — Security tests

- Status: `fail`; target: 100% pass
- Checks: 8/11 passed (3 failed); threat rows: 10/12 passed (2 failed); tests: 48/51 passed (3 todo_failed)

| Check | Status | Detail |
| --- | --- | --- |
| G9.1 | pass | path jail matrix passed |
| G9.2 | pass | traversal WACZ rejected with no writes outside temp |
| G9.3 | pass | 22 SSRF cases blocked |
| G9.4 | pass | redirects, timeout, oversize, and DNS rebinding passed |
| G9.5 | pass | bomb fixtures bounded (1251 ms total) |
| G9.6 | pass | prompt injection bounds and no auto-fetch verified |
| G9.7 | pass | tamper, truncate, and missing artifact files detected |
| G9.8 | fail | missing sidecar provenance must be detected (E_ARTIFACT_CORRUPT) or reported via fallback warning |
| G9.9 | pass | secret hygiene scan passed |
| G9.10 | fail | logs directory missing: /tmp/moon-warc-home-00HUYi/logs |
| G9.11 | fail | orphan artifact directory was not removed; ; true !== false; |

Threat-model rows:

| Area | Status | Detail |
| --- | --- | --- |
| Path jail | pass | all path jail cases rejected or accepted literally |
| WACZ/ZIP traversal | pass | traversal/absolute/drive entries rejected with E_ARCHIVE_CORRUPT; no writes outside temp |
| SSRF | pass | redirect, downgrade, loop, timeout, oversize, and rebinding cases blocked or bounded |
| Compression bombs | pass | gzip/ZIP bombs, nested members, empty stored blocks, huge record, truncated archive bounded; server healthy |
| Multi-agent isolation | pass | all mapped tests passed |
| Duplicate execution | pass | all mapped tests passed |
| Prompt injection | pass | archive-derived strings bounded, labeled untrusted, control chars stripped, no auto-fetch |
| Unauthorized remote | pass | all mapped tests passed |
| DNS rebinding | pass | mixed A records rejected; rebinding pinned first IP with zero requests to second IP |
| Command/SQL injection | pass | all mapped tests passed |
| Artifact integrity | fail | failing tests: [G9] G9.8 Missing artifact sidecar provenance is detected or logged as a fallback warning (todo_failed); [G9] G9.11 Orphan artifact directories without DB rows are removed by GC (todo_failed) |
| Secret hygiene | fail | failing tests: [G9] G9.10 Structured JSONL logs exist under $MOON_WARC_HOME/logs with rotation and 14-day retention (todo_failed) |

| Open defect | Severity | Status | Title |
| --- | --- | --- | --- |
| D7 | P2 | open | Orphan artifact directories (no DB row) are not garbage-collected |
| D8 | P2 | open | Structured JSONL logs under $MOON_WARC_HOME/logs/ are not implemented |
| D10 | P2 | open | Artifact sidecar provenance deletion is not detected and no fallback warning is logged |

### G10 — Idempotency / duplicate execution

- Status: `pass`; target: 100% pass
- Tests: 19/19 passed; checks: 4/4; scenarios: 10/10

| Check | Status | Detail |
| --- | --- | --- |
| G10.1 | pass | concurrent same-key retry produced one job and one artifact |
| G10.2 | pass | sequential replay verified for register, validate, extract, analyze, dedup, export |
| G10.3 | pass | crash recovery resumed on attempt 2 with partial artifact cleanup |
| G10.4 | pass | key scope and hash conflict verified |

- D7 (orphan artifact directories not GC'd) is an artifact GC gap tracked under G9 T11 and G15; it does not affect idempotency or duplicate execution.

### G11 — Resource budgets

- Status: `fail`; target: 100% enforced
- Checks: 6/14 passed (8 failed); limits: 41/46 passed (4 failed, 1 n/a, 0 missing); tests: 30/38 passed (8 todo_failed)

| Check | Status | Detail |
| --- | --- | --- |
| G11.1 | fail | E_LIMIT_EXCEEDED; ; false !== true; |
| G11.2 | fail | Expected values to be strictly equal:; + actual - expected; ; + undefined; - 8589934592; |
| G11.3 | fail | Expected values to be strictly equal:; + actual - expected; ; + undefined; - 268435456; |
| G11.4 | fail | Expected values to be strictly equal:; ; undefined !== 2; |
| G11.5 | pass | config defaults, hard caps, schema maxima, and 46 limit statuses recorded |
| G11.6 | pass | MAX_SNAPSHOT_BODY_BYTES and MAX_BODY_PREVIEW_BYTES enforced |
| G11.7 | pass | document limits and preview caps enforced |
| G11.8 | pass | artifact list truncated at 128 with artifacts_truncated=true |
| G11.9 | pass | agent cap 2 and tenant cap 4 enforced |
| G11.10 | pass | export document/byte caps reject over-budget exports; split export within 64 parts |
| G11.11 | fail | analyze_corpus_quality details.limit; + actual - expected; ; + '--max-documents'; - 'MAX_ANALYZE_DOCUMENTS'; |
| G11.12 | fail | Expected values to be strictly equal:; + actual - expected; ; + '--max-bytes'; - 'MAX_EXPORT_BYTES'; |
| G11.13 | fail | Expected values to be strictly equal:; + actual - expected; ; + undefined; - 'MAX_EXPORT_PARTS'; |
| G11.14 | fail | The validation function is expected to return "true". Received false; ; Caught error:; ; AppError: File exceeds limit (100 bytes). |

| Open defect | Severity | Status | Title |
| --- | --- | --- | --- |
| D3 | P1 | open | MAX_DECOMPRESSED_BYTES (8 GiB cumulative per archive across a job) is not implemented or configurable |
| D4 | P2 | open | MAX_RECORDS is enforced only for search index records, not inspect/validate/extract |
| D5 | P2 | open | E_LIMIT_EXCEEDED details shape gaps |
| D9 | P2 | open | Documented MAX_RECORD_BYTES, MAX_HEADER_BYTES, and WORKERS limits do not match implementation |

### G12 — Error taxonomy

- Status: `fail`; target: All 24 codes mapped; >= 20 exercised
- Checks: 6/9 passed (3 failed); codes mapped 24/24, exercised 24/24; target_met `true`; tests: 43/46 passed (3 todo_failed)

| Check | Status | Detail |
| --- | --- | --- |
| G12.1 | pass | 24 error codes and 12 tool names match contract |
| G12.2 | pass | tool-level error codes exercised with retryable and details shapes |
| G12.3 | pass | job and artifact error codes exercised |
| G12.4 | pass | transport, upstream, and adapter error codes exercised |
| G12.5 | fail | Expected values to be strictly equal:; ; undefined !== 0; |
| G12.6 | fail | schema validation error must include structuredContent |
| G12.7 | pass | 12 tool error lists are valid subsets of the 24-code taxonomy |
| G12.9 | fail | validate_archive error list must include E_RATE_LIMITED |
| G12.8 | pass | error envelope bounds and sanitization verified |

| Open defect | Severity | Status | Title |
| --- | --- | --- | --- |
| D1 | P1 | open | Schema validation errors bypass the error envelope and provenance |
| D5 | P2 | open | E_LIMIT_EXCEEDED details shape gaps |
| D6 | P2 | open | E_VALIDATION_FAILED details omit documented warning_count |
| D11 | P2 | open | tools.md per-tool error lists omit E_RATE_LIMITED for job-capable tools |

### G13 — Core regression

- Gates: 9/9 passed; all_pass `true`
- Toolchain: moon 0.1.20261218 (6ec65ea 2026-12-18) ~/.moon/bin/moon; moonc v1.0.0-rc3+59b6157b9 (2026-12-22) ~/.moon/bin/moonc; moonrun 0.1.20261218 (6ec65ea 2026-12-18) ~/.moon/bin/moonrun; Node v24.24.0; Python 3.12.3; linux 5.4.241-1-tlinux4-0025.20 x64

| Gate | Command | Pass | Detail |
| --- | --- | --- | --- |
| moon_check | moon check --warn-list @a --target all | pass | targets all |
| moon_test | moon test --warn-list @a --target all | pass | 4 targets |
| moon_fmt_check | moon fmt --check | pass |  |
| mbti_diff | moon info && git diff --exit-code -- '*.mbti' && test -z "$(git ls-files --others --exclude-standard -- '*.mbti')" | pass |  |
| verify_interop | /root/.capy/work/interop-venv/bin/python scripts/verify_interop.py | pass | 24/24 fixtures |
| check_docs | python3 tools/gates/check_docs.py | pass |  |
| check_bench | python3 tools/gates/check_bench.py | pass |  |
| check_notice | python3 tools/gates/check_notice.py | pass |  |
| check_package | python3 tools/gates/check_package.py | pass |  |

MoonBit test targets:

| Target | Total | Passed | Failed |
| --- | --- | --- | --- |
| wasm | 732 | 732 | 0 |
| wasm-gc | 688 | 688 | 0 |
| js | 732 | 732 | 0 |
| native | 732 | 732 | 0 |

### G14 — Docs / CI

- Repository: `XinOrigin/moon-warc`; PR #79; branch `capy/prepare-v090-mcp-first` → `main`; head `d448da3e7b5bba19d22ddfc1773de43c1962fc5c`
- Workflow: Check and Test; run [51764532846](https://github.com/XinOrigin/moon-warc/actions/runs/51764532846); status `completed`, conclusion `success`; jobs 5/5
- Docs gates: check_docs `pass`, check_docs_actual_tests `pass`, version `0.9.0`, test_count `732/688`

| CI job | Conclusion |
| --- | --- |
| mcp | success |
| interop | success |
| check-all-targets (ubuntu-latest) | success |
| check-all-targets (windows-latest) | success |
| check-all-targets (macos-latest) | success |

Previous recorded runs:

| Run | Head | Conclusion |
| --- | --- | --- |
| [51762892898](https://github.com/XinOrigin/moon-warc/actions/runs/51762892898) | c6463c7 | success |
| [51763432472](https://github.com/XinOrigin/moon-warc/actions/runs/51763432472) | bcaceb4 | success |

Recorded notes in `ci.json`:

- Run 51764532846 is the CI run for the release PR branch at head d448da3 (5/5 jobs success), after merging main (PR #78 HTTP acceptance evidence).
- Pushing this ci.json creates a new head commit; its CI run is reported in the PR/thread and is expected to be green as well.

### G15 — Retention / GC

- Status: `pass`; target: 100% pass
- Tests: 15/15 passed; checks: 4/4; retention classes: 3/3; reaper steps: 9/9

| Check | Status | Detail |
| --- | --- | --- |
| G15.1 | pass | ephemeral 24 h, standard 30 d, pinned survives; GC and explicit delete verified |
| G15.2 | pass | reaper steps 1-9 verified with injected clock and idempotent second run |
| G15.4 | pass | idempotency key replays at 23 h and is replaced after 24 h |
| G15.5 | pass | retention classes (3), reaper steps (9), threat rows (12), provenance audit rules (5) mapped |

- D7 (orphan artifact directories without DB rows are not GC'd) is listed as a cross-reference defect; all G15 target checks (ephemeral 24 h, standard 30 d, pinned survives, GC removes rows/files, orphan temp/blob cleanup, job/audit retention) pass.

### G16 — Sync latency (target)

- Tools within target: 6/6; runs per tool: 20; p95 method: nearest-rank: sorted[ceil(0.95 * n) - 1]
- Max p95: 12.23 ms; environment: AMD EPYC 9K65 192-Core Processor, 8 cores, 16.0 GiB, linux 5.4.241-1-tlinux4-0025.20

| Tool | Fixture | Runs | p50 ms | p95 ms | Threshold ms | Pass |
| --- | --- | --- | --- | --- | --- | --- |
| inspect_archive | docs/sample-cli.warc.gz | 20 | 4.21 | 7.39 | 2000 | yes |
| validate_archive | docs/sample-cli.warc.gz | 20 | 4.90 | 8.42 | 3000 | yes |
| search_snapshots | mcp/acceptance/fixtures/history.warc | 20 | 0.77 | 1.25 | 2000 | yes |
| get_snapshot | mcp/acceptance/fixtures/history.warc | 20 | 3.67 | 7.64 | 1000 | yes |
| compare_snapshots | mcp/acceptance/fixtures/history.warc | 20 | 5.77 | 11.69 | 2000 | yes |
| job_submit_accepted | mcp/acceptance/fixtures/corpus.warc | 20 | 1.66 | 12.23 | 500 | yes |

### G17 — Job throughput (target)

- Jobs: 5/5 completed in 774.27 ms = 64.58 jobs/10 s (target ≥ 1); pass `true`
- Large index: 34020406 bytes (32.4 MiB; target ≥ 31500000 bytes / 30.0 MiB); MCP cold search 812.74 ms, CLI index 659.84 ms (target ≤ 30000 ms); pass `true`
- Fixture: generated large.warc.gz (34 MB synthetic WARC.GZ; 31.5 MB Common Crawl excerpt absent)
- Environment: AMD EPYC 9K65 192-Core Processor, 8 cores, 16.0 GiB, linux 5.4.241-1-tlinux4-0025.20

### G18 — Acceptance report

- Generator: [mcp/scripts/acceptance-report.mjs](../scripts/acceptance-report.mjs)
- Inputs: 17/17 evidence JSON files parsed
- Sections: gate table G1–G18, versions/environment, evidence provenance, per-gate details, defects, known gaps, commands, release checklist.
- Layout: this file (`summary.md`) is the G18 report; the runner's stdio task summary is [stdio-summary.md](stdio-summary.md) and its raw JSON is [summary.json](summary.json); the HTTP runner summary is [http/summary.md](http/summary.md) and [http/summary.json](http/summary.json).

## Defects

| Metric | Value |
| --- | --- |
| Total triaged | 44 |
| P0 / P1 / P2 totals | 1 / 18 / 25 |
| Fixed | 35 |
| Open P0 | 0 |
| Open P1 | 0 |
| Open P2 | 9 (2 accepted, 7 unresolved) |
| G7 gate status | passed (gate_pass true) |

Open / accepted defects in `defects.json`:

| ID | Severity | Status | Component | Title |
| --- | --- | --- | --- | --- |
| D-035 | P2 | open | mcp/scripts | error-matrix.mjs and exit-probe.mjs still target the old two-tool contract and are not in CI |
| D-036 | P2 | open | docs/mcp | tools.md DeduplicateResult examples use sha256: prefix for content_sha256 while CLI emits bare lowercase hex |
| D-037 | P2 | open | docs/mcp | Multi-member WACZ logical coordinate domain (virtual concatenation across members) is not explicitly documented in job-artifact-model.md §2 |
| D-038 | P2 | accepted | mcp/schema | Unknown identity fields (tenant_id/agent_id) are rejected by SDK schema validation as JSON-RPC -32602 rather than an E_INVALID_ARGUMENT envelope |
| D-039 | P2 | accepted | mcp/schema | tools/list JSON Schema does not emit top-level oneOf for get_snapshot/analyze_corpus_quality or maxProperties for register_archive.metadata |
| D-041 | P2 | open | corpus | MOON-101 P2s: corpus_eval profile fallback silently accepts typos; thresholds tuned in-sample; CORPUS_EVAL.md baseline stale; emit_text/emit_view near-duplicate; heuristic edge cases |
| D-042 | P2 | open | perf | MOON-102 P2s: recs_gz_indexed fast path trusts caller records; eq_ci ASCII-only; eager CRC table; no targeted unit tests for new perf branches |
| D-043 | P2 | open | mcp/schema | Timestamp result schema is z.string() rather than 4-17 digit regex; malformed WARC raw_date fallback |
| D-044 | P2 | open | mcp | MOON-91 P2-C nits: compare_snapshots denial audit records only left.archive_id; registerToolsOnServer monkey-patches SDK private _requestHandlers; myersDiff fallback lacks diff_mode label |

Open defects reported by gate evidence JSONs (G8–G12/G15):

| ID | Severity | Status | Gate(s) | Source evidence | Title |
| --- | --- | --- | --- | --- | --- |
| D1 | P1 | open | G8, G12 | provenance.json, errors.json | Schema validation errors bypass the error envelope and provenance |
| D2 | P1 | open | G8 | provenance.json | Idempotent replay provenance is inconsistent for job-capable tools |
| D3 | P1 | open | G11 | budgets.json | MAX_DECOMPRESSED_BYTES (8 GiB cumulative per archive across a job) is not implemented or configurable |
| D4 | P2 | open | G11 | budgets.json | MAX_RECORDS is enforced only for search index records, not inspect/validate/extract |
| D5 | P2 | open | G11, G12 | budgets.json, errors.json | E_LIMIT_EXCEEDED details shape gaps |
| D6 | P2 | open | G12 | errors.json | E_VALIDATION_FAILED details omit documented warning_count |
| D7 | P2 | open | G9, G15 | security.json, retention.json | Orphan artifact directories (no DB row) are not garbage-collected |
| D8 | P2 | open | G9 | security.json | Structured JSONL logs under $MOON_WARC_HOME/logs/ are not implemented |
| D9 | P2 | open | G11 | budgets.json | Documented MAX_RECORD_BYTES, MAX_HEADER_BYTES, and WORKERS limits do not match implementation |
| D10 | P2 | open | G9 | security.json | Artifact sidecar provenance deletion is not detected and no fallback warning is logged |
| D11 | P2 | open | G12 | errors.json | tools.md per-tool error lists omit E_RATE_LIMITED for job-capable tools |
| D12 | P2 | open | G8 | provenance.json | Artifact sidecar provenance omits archive_id while the artifacts row links archive_id |

**Registry discrepancy:** these gate-evidence defects use a separate `D1`–`D12` numbering and are not present in `defects.json`'s `D-001`–`D-044` triage. 3 open P0/P1 defect(s) are reported here (D1 P1, D2 P1, D3 P1), while `defects.json` records 0 open P0 and 0 open P1. Re-triage `defects.json` when the evidence JSONs are refreshed.

## Known gaps and discrepancies

- **Blocking gates not passing:** G2 (blocked_external), G8 (failed), G9 (failed), G11 (failed), G12 (failed). See per-gate details for failing checks.
- **G2 blocked_external:** 0/2 independent hosts verified; no host from the G2 list was detected on the evidence machine. Raw JSON-RPC and official SDK client runs complete the Archive Audit workflow as protocol validators, but they do not count toward G2. Two independent hosts (e.g. Claude Code + Codex CLI, or Cursor + VS Code Copilot) must run a workflow on a machine where they are installed.
- **Defect registry discrepancy:** `defects.json` records 0 open P0/P1, but gate evidence JSONs list open P1 defects D1 (G8/G12), D2 (G8), D3 (G11). G7 is reported from `defects.json` as recorded; treat it as provisional until the registry is reconciled.
- **Evidence drift:** evidence JSONs were captured at different commits (39539c0, a1ed1d3, ae97faa, cf6be0f, d448da3) and timestamps; CLI version is recorded as 0.8.8 in earlier evidence and 0.9.0 in the acceptance summaries. Regenerate all evidence on the release commit before tagging.
- **G14 CI evidence scope:** `ci.json` records run 51764532846 for PR #79 head `d448da3` (5/5 jobs success). The current report PR's CI run is separate and not captured in `ci.json`.
- **G6 evidence source:** there is no standalone `isolation.json`; G6 is derived from the two 3-agent isolation tests recorded in `security.json` (both pass).
- **HTTP adaptation:** register_archive path sources adapted to HTTPS fixture server (https://127.0.0.1:34889) via MOON_WARC_TEST_ALLOW_ORIGIN and NODE_EXTRA_CA_CERTS.
- **A10 / G17 fixture:** generated large.warc.gz (34 MB synthetic WARC.GZ; 31.5 MB Common Crawl excerpt absent).
- **G16/G17 reference machine:** AMD EPYC 9K65 192-Core Processor, 8 cores, 16.0 GiB, linux 5.4.241-1-tlinux4-0025.20; latency/throughput numbers are machine-specific.
- **Accepted P2s:** D-038 (Unknown identity fields (tenant_id/agent_id) are rejected by SDK schema validation as JSON-RPC -32602 rather than an E_INVALID_ARGUMENT envelope); D-039 (tools/list JSON Schema does not emit top-level oneOf for get_snapshot/analyze_corpus_quality or maxProperties for register_archive.metadata).
- **Report layout:** [summary.md](summary.md) is the G18 report; the runner's stdio task summary is [stdio-summary.md](stdio-summary.md) and its raw JSON is [summary.json](summary.json); the HTTP runner summary is [http/summary.md](http/summary.md) and [http/summary.json](http/summary.json).

## Commands

Build:

```bash
cd mcp && npm ci && npm run build
cd .. && moon build cmd/moon-warc --target native --release
```

Acceptance runner (stdio and Streamable HTTP):

```bash
node mcp/acceptance/runner.mjs --transport stdio
node mcp/acceptance/runner.mjs --transport http
```

Evidence scripts (run from the repository root after building the CLI and `mcp/`):

```bash
node mcp/scripts/acceptance-evidence.mjs   # G8-G12, G15 -> provenance/security/idempotency/budgets/errors/retention.json
node mcp/scripts/latency.mjs               # G16 -> latency.json
node mcp/scripts/throughput.mjs            # G17 -> throughput.json
node mcp/scripts/core-regression.mjs       # G13 -> core-regression.json
node mcp/scripts/hosts.mjs                 # G2  -> hosts.json
node mcp/scripts/acceptance-report.mjs     # G18 -> mcp/acceptance/summary.md
```

Core gates recorded in `core-regression.json`:

```bash
moon check --warn-list @a --target all
moon test --warn-list @a --target all
moon fmt --check
moon info && git diff --exit-code -- '*.mbti' && test -z "$(git ls-files --others --exclude-standard -- '*.mbti')"
/root/.capy/work/interop-venv/bin/python scripts/verify_interop.py
python3 tools/gates/check_docs.py
python3 tools/gates/check_bench.py
python3 tools/gates/check_notice.py
python3 tools/gates/check_package.py
```

The interop command is recorded with the evidence machine's virtualenv path; CI runs `python3 scripts/verify_interop.py`.

Transport verification commands recorded in `transports.json`:

```bash
cd mcp && npm test
cd mcp && npm run test:inspector
npx --yes @modelcontextprotocol/inspector@2.20.0 --cli --transport http --server-url http://127.0.0.1:<port>/mcp --header 'Authorization: Bearer <token>' --method tools/list --strict
```

CI run recorded in `ci.json`: [51764532846](https://github.com/XinOrigin/moon-warc/actions/runs/51764532846) (Check and Test, PR #79, head `d448da3`).

Runner output layout: stdio writes `mcp/acceptance/tasks/*.json`, `summary.json`, `stdio-summary.md`, and `workflows.json`; HTTP writes `mcp/acceptance/http/tasks/*.json`, `http/summary.json`, `http/summary.md`, and `http/workflows.json`. `mcp/acceptance/summary.md` is reserved for this G18 report.

## Release checklist (v0.9)

- [ ] All G1–G15, G18 gates pass; G16/G17 targets measured and reported — 11/16 blocking gates passed; failed: G8, G9, G11, G12; blocked_external: G2; targets 2/2 met
- [x] 30-task suite ≥ 27/30 on stdio and ≥ 27/30 on HTTP — stdio 30/30, HTTP 30/30
- [ ] ≥ 2 hosts complete a workflow; MCP Inspector validates 12 tools on both transports — Inspector stdio passed, HTTP passed (12 tools, 0 errors); independent hosts 0/2 (blocked_external)
- [x] 3-agent isolation suite passes (local + HTTP) — 2/2 isolation tests pass in security.json
- [ ] Security test matrix passes; 0 open P0/P1 — G9 status fail (8/11 checks); defects.json open P0/P1 0/0; gate evidence open P1 D1, D2, D3
- [ ] Provenance audit 100% — G8 status fail (2/5 checks; artifact_archive_link_mismatches 5)
- [x] MoonBit core regression gates green (4 targets, strict check, fmt, .mbti, interop 24/24, docs/bench/notice/package gates) — 9/9 gates pass; moon test 732/732 wasm/js/native, 688/688 wasm-gc; interop 24/24
- [x] CI 4/4 green on the release PR — recorded run 51764532846 (PR #79, head d448da3): 5/5 jobs success; docs gates pass; current report PR CI is verified on GitHub
- [x] `mcp/acceptance/summary.md` published with commands, versions, commit, results, and raw evidence paths — generated by mcp/scripts/acceptance-report.mjs from 17/17 evidence files; runner stdio summary at stdio-summary.md
- [ ] Docs updated: mcp/README.md (install/run), tool descriptions, docs/mcp/ contract versions, CHANGELOG.md, README.md/README.en.md/dossier only if claims change (keep docs gates green) — manual review; docs gates pass (check_docs.py) but release-note content is not machine-verified by acceptance evidence
- [ ] v0.9 tag/release notes state the MCP layer is new in v0.9 and list known limitations (no WACZ publisher signature verification, no Brotli/Zstd, local same-user isolation, prompt-injection residual risk) — manual; tag/release notes not yet published
