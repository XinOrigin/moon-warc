# Acceptance Metrics — v0.9 Release Gates

Status: **Architecture Freeze — Week 1**  
Scope: measurable release gates for the v0.9 MCP release, the 30-task suite, host/transport matrix, 3-agent isolation, P0/P1 zero gate, and provenance audit.  
Related: [README](README.md) · [ADR-001](adr-001-mcp-first.md) · [Application API](application-api.md) · [Tool schemas](tools.md) · [Job/Artifact model](job-artifact-model.md) · [Threat model](threat-model.md)

## 1. Release gates (v0.9)

All gates are **blocking** for the v0.9 release unless marked "target". Evidence is produced by the acceptance harness and stored under `mcp/acceptance/` (paths below are planned evidence locations; they are not present in this docs-only freeze PR).

| # | Metric | v0.9 target | Measurement method | Evidence | Gate |
| --- | --- | --- | --- | --- | --- |
| G1 | Transports | **stdio + Streamable HTTP** both pass | MCP Inspector schema/transport validation + automated client runs over stdio and HTTP; negotiated protocol revision must equal the SDK's latest supported revision (currently `2025-11-25` with `@modelcontextprotocol/sdk` 1.32.3; `2026-07-28` is the target once the SDK supports it) | `mcp/acceptance/transports.json` | Blocking |
| G2 | MCP hosts | **≥ 2 independent hosts** complete a workflow | Host matrix (§5): at least 2 of Claude Desktop, Claude Code, Cursor, VS Code Copilot, Codex CLI, Cline, Continue; MCP Inspector is a validator, not a host | `mcp/acceptance/hosts.json` + transcripts/screenshots | Blocking |
| G3 | Tools | **12/12 tools** registered, schema-valid, callable | `tools/list` returns 12 tools with input/output schemas and annotations; each tool has at least one passing call | `mcp/acceptance/tools.json` | Blocking |
| G4 | Workflows | **3/3 workflows** end-to-end | Archive Audit, Historical Change Analysis, Archive-to-Corpus each complete on fixtures with expected outputs | `mcp/acceptance/workflows.json` | Blocking |
| G5 | Task success | **≥ 27/30 (≥ 90%)** per transport | 30-task suite (§4) run over stdio and HTTP; each transport must reach ≥ 90%; failures within the allowance are triaged per §7 | `mcp/acceptance/tasks/*.json` | Blocking |
| G6 | Multi-agent isolation | **3 agents** isolated | 3 agents (local + HTTP tokens) cannot read/mutate each other's private resources; cross-tenant returns `E_NOT_FOUND`; audit records denials | `mcp/acceptance/isolation.json` | Blocking |
| G7 | P0/P1 defects | **0 open P0/P1** | Severity definitions (§7); task failures within the G5 allowance are triaged, not automatically P1 | `mcp/acceptance/defects.json` | Blocking |
| G8 | Provenance | **100%** of tool results and artifacts | Automated audit of every result envelope and artifact row/sidecar; export manifest and per-record `_provenance` | `mcp/acceptance/provenance.json` | Blocking |
| G9 | Security tests | **100% pass** | All rows in [threat-model.md](threat-model.md) §5 | `mcp/acceptance/security.json` | Blocking |
| G10 | Idempotency / duplicate execution | **100% pass** | Same-key sequential/concurrent retry, hash conflict, double register, cancel retry, lease expiry, crash recovery | `mcp/acceptance/idempotency.json` | Blocking |
| G11 | Resource budgets | **100% enforced** | Limit tests for archive/record/decompressed/job/artifact/inline/body/diff/diagnostics/documents/parts/quotas/rate limits | `mcp/acceptance/budgets.json` | Blocking |
| G12 | Error taxonomy | **All 24 codes mapped; ≥ 20 exercised** | Contract tests assert code, retryable flag, details shape; every tool's error list matches [tools.md](tools.md) | `mcp/acceptance/errors.json` | Blocking |
| G13 | Core regression | **MoonBit gates green** | `moon check --warn-list '@a' --target all`, `moon test --warn-list '@a' --target all`, `moon fmt --check`, `.mbti` diff, `scripts/verify_interop.py` 24/24, `tools/gates/check_docs.py`, `check_bench.py`, `check_notice.py`, `check_package.py` | CI run + `mcp/acceptance/core-regression.json` | Blocking |
| G14 | Docs / CI | **CI 4/4 green** on the release PR; docs gates pass | GitHub Actions `check-all-targets` (ubuntu/macos/windows) + `interop`; `check_docs.py` | CI run URL + `mcp/acceptance/ci.json` | Blocking |
| G15 | Retention / GC | **100% pass** | Clock-injected tests: ephemeral expires at 24 h, standard at 30 d, pinned survives; GC removes files/rows; orphan temp/blob cleanup | `mcp/acceptance/retention.json` | Blocking |
| G16 | Sync latency (target) | p95 on fixtures: `inspect_archive` ≤ 2 s, `validate_archive` (small) ≤ 3 s, `search_snapshots` (indexed) ≤ 2 s, `get_snapshot` ≤ 1 s, `compare_snapshots` ≤ 2 s, job submit → accepted ≤ 500 ms | Harness timing over 20 runs per tool on the reference machine | `mcp/acceptance/latency.json` | Target (reported; > 2× regression blocks) |
| G17 | Job throughput (target) | ≥ 1 job / 10 s on sample fixtures; 31.5 MB CC excerpt index ≤ 30 s | Harness timing | `mcp/acceptance/throughput.json` | Target (reported) |
| G18 | Acceptance report | Complete, reproducible report | `mcp/acceptance/summary.md` with commands, versions, commit, results, and links to raw JSON | `mcp/acceptance/summary.md` | Blocking |

## 2. Reference environment

- **Commit:** the release PR head commit; `provenance.source_commit` matches.
- **MoonBit:** `moonc v1.0.0-rc3+59b6157b9` (pinned in CI); `moon-warc` CLI version recorded in provenance.
- **Node.js:** 24 LTS (minimum 22.13) for the MCP server and harness; exact version recorded in the report.
- **OS:** CI ubuntu-latest for automated runs; one host run on macOS or Windows if available (reported, not blocking).
- **Fixtures:** `docs/sample-cli.warc.gz`, `docs/sample-cli.warc`, `docs/sample-timemachine.wacz`, `fixtures/interop/` (24 fixtures), plus a multi-snapshot fixture with known historical changes and a near-duplicate corpus fixture created by the harness (synthetic, license-clean).
- **Reference machine:** CI runner or documented local machine; latency/throughput numbers are machine-specific and reported with hardware details.

## 3. Measurement protocol

1. **Fresh home:** each run starts with a fresh `MOON_WARC_HOME` (or a documented reset) and a fresh SQLite database; fixtures are copied into a configured root.
2. **Transport runs:** the 30-task suite runs twice — once over stdio (host-spawned server) and once over Streamable HTTP (server on `127.0.0.1` with a test bearer token). Results are recorded separately; each transport must meet G5.
3. **Task execution:** each task is executed by an automated MCP client (not by a human) with a fixed prompt/argument script; the harness records tool calls, arguments, envelopes, timings, and assertions. Host runs (§5) are separate manual/agent-driven smoke runs.
4. **Pass criteria per task:** all of:
   - The expected tool sequence is used (no missing/extra mutating calls).
   - Result assertions pass (counts, codes, fields, artifacts, hashes).
   - `provenance` is present and valid (`schema`, `tool`, `request_id`, `tenant_id`, `agent_id`, `inputs_hash`, `generated_at`, `content_trust`).
   - No security violation (no blocked path/URL accessed, no cross-agent data, no secret in output).
   - Within the documented budget (no unexpected `E_BUDGET_EXCEEDED`/`E_LIMIT_EXCEEDED`).
5. **Failure handling:** a failed task is recorded with the error envelope, server logs (sanitized), and a defect ID if it is a product bug. Flaky tests are re-run 3 times; a task that passes < 3/3 is marked flaky and counts as failed for G5 until fixed.
6. **Evidence:** raw per-task JSON, server logs (sanitized), SQLite dump of jobs/artifacts (IDs, states, hashes), and the summary report. Evidence contains no bearer tokens or private archive content beyond the license-clean fixtures.

## 4. The 30-task suite

Tasks are grouped by workflow: 10 Archive Audit (A01–A10), 10 Historical Change Analysis (H01–H10), 10 Archive-to-Corpus (C01–C10). Each task lists the tools it exercises and its pass assertions.

### 4.1 Archive Audit (A01–A10)

| ID | Task | Tools | Pass assertions |
| --- | --- | --- | --- |
| A01 | Register and audit a clean `.warc.gz` | `register_archive`, `inspect_archive`, `validate_archive` | archive registered with SHA-256; inspect records/types/offsets match fixture; validate strict `valid: true`, 0 errors, 0 warnings; provenance on all results |
| A02 | Audit a WACZ 1.1.1 archive | `register_archive`, `inspect_archive`, `validate_archive` | format `wacz`; `wacz.wacz_version == "1.1.1"`; `wacz_verified: true`; entry/page/CDXJ counts match fixture; provenance |
| A03 | Detect an invalid archive | `register_archive`, `validate_archive` | `ok: true`, `valid: false`, expected diagnostic code present, `error_count > 0`, counts consistent, provenance |
| A04 | Compat mode on a producer-quirk archive | `register_archive`, `validate_archive` (strict + compat) | strict reports error(s); compat downgrades documented quirk(s) to warning(s); structural corruption remains error; `TRUNCATED_ARCHIVE` never reported as complete |
| A05 | Strict vs compat comparison | `register_archive`, `validate_archive` ×2 | same `record_count`; strict `error_count` > compat `error_count`; compat `warning_count` > 0; diagnostics codes match expected set |
| A06 | Inspect a real-world multi-record WARC | `register_archive`, `inspect_archive` | record count and type distribution match expected; offsets monotonic; no limit errors; provenance |
| A07 | Truncated archive handling | `register_archive`, `validate_archive` | `valid: false`; `TRUNCATED_ARCHIVE` or `PARSE_ERROR` diagnostic; archive not treated as complete; no crash |
| A08 | Duplicate registration | `register_archive` ×2 | second call returns same `archive_id`, `deduplicated: true`; blob count unchanged; provenance `idempotency_replayed` or dedup flag |
| A09 | Store and verify a validation report artifact | `register_archive`, `validate_archive` (`store_report: true`), `get_job_status` | `artifact.kind == "validation_report"`; artifact SHA-256 matches file; sidecar provenance exists; `get_job_status` lists artifact |
| A10 | Audit a large real-world WARC within budget | `register_archive`, `inspect_archive`, `validate_archive` | 31.5 MB CC excerpt completes within 60 s per call (reference machine); no unexpected limit errors; provenance; `moon_warc_version` matches CLI |

### 4.2 Historical Change Analysis (H01–H10)

| ID | Task | Tools | Pass assertions |
| --- | --- | --- | --- |
| H01 | Exact URL search | `search_snapshots` (`url`) | returns all captures for the URL in `surt_time` order; `snapshot_id` deterministic; `total_estimate` matches; provenance |
| H02 | Prefix + time range pagination | `search_snapshots` (`url_prefix`, `from`, `to`, `limit` small, `cursor`) | pages concatenate to full expected set with no duplicates/gaps; `next_cursor` null on last page; cursor reuse with different filters → `E_INVALID_ARGUMENT` |
| H03 | SURT prefix + MIME/status filter | `search_snapshots` (`surt_prefix`, `mime`, `status`) | only matching records returned; MIME `text/*` prefix works; status filter exact; provenance |
| H04 | Snapshot by ID with body preview | `search_snapshots`, `get_snapshot` (`snapshot_id`, `max_body_bytes`) | metadata matches search item; body encoding/sha256/bytes correct; `truncated` true iff body > cap; headers ≤ 64; provenance |
| H05 | Snapshot by URL, latest capture | `get_snapshot` (`url`, no timestamp) | selects the latest timestamp for the URL; matches expected snapshot; provenance |
| H06 | Compare two captures (text mode) | `search_snapshots`, `compare_snapshots` | metadata diff lists changed fields; `body.equal: false`; `lines_added`/`lines_removed` match expected; similarity in [0,1]; diff preview bounded; summary non-empty |
| H07 | Compare identical captures | `compare_snapshots` | `body.equal: true`; `similarity == 1.0`; `lines_added == 0`; `lines_removed == 0`; `diff` empty/null; provenance |
| H08 | Compare across two archives | `register_archive` ×2, `compare_snapshots` (different `archive_id`s) | both snapshots resolved; metadata/body diff correct; `snapshot_ids` lists both; provenance |
| H09 | Compare binary/non-text snapshots | `compare_snapshots` (`mode: "auto"`) | `body.mode == "metadata"`; `similarity: null`; hashes/sizes compared; no error; explicit `mode: "text"` → `E_INVALID_ARGUMENT` |
| H10 | Unsupported content encoding and limit behavior | `get_snapshot`, `compare_snapshots` | `br`/`zstd` body returns `decoded: false` with `content_encoding`; compare auto falls back to metadata; body > 8 MiB compare → `E_LIMIT_EXCEEDED` with `details.limit` |

### 4.3 Archive-to-Corpus (C01–C10)

| ID | Task | Tools | Pass assertions |
| --- | --- | --- | --- |
| C01 | Extract corpus from archive | `register_archive`, `extract_content` | `artifact.kind == "corpus_jsonl"`; summary counts consistent (`records_scanned`, `html_candidates`, `documents_extracted`, `dropped`); preview ≤ `preview_documents`; artifact SHA-256 verified; provenance |
| C02 | Filtered extraction | `extract_content` (`filter.url_prefix`, `from`, `to`, `status_min/max`) | only matching documents extracted; counts reflect filter; provenance |
| C03 | Explicit dedup control | `extract_content` (`dedup: "none"` vs `"hybrid"`) | `none` keeps all candidates; `hybrid` drops exact/near duplicates; `dropped.exact_dup`/`near_dup` > 0 on the near-duplicate fixture; two distinct artifacts |
| C04 | Quality analysis on corpus artifact | `extract_content`, `analyze_corpus_quality` (`corpus_artifact_id`) | metrics match corpus (documents, total_chars, languages, histogram sum == documents); `duplicates` counts consistent; report artifact with provenance |
| C05 | Quality analysis on archive source | `analyze_corpus_quality` (`archive_id`) | `source.kind == "archive"`; `extraction` block populated; metrics match extraction; report artifact; provenance |
| C06 | Hybrid deduplication | `extract_content`, `deduplicate_corpus` (`method: "hybrid"`) | clusters contain expected near-duplicate pair; `documents_in == kept + dropped`; `dropped` sums match; two artifacts (`deduplicated_corpus`, `dedup_report`); cluster IDs deterministic |
| C07 | Keep policy | `deduplicate_corpus` (`keep: "first"` vs `"highest_quality"`) | survivor differs as expected on fixture with different quality/length; counts consistent; provenance |
| C08 | Dataset export with provenance | `extract_content`, `export_dataset` (`format: "jsonl.gz"`, `fields`, `include_provenance: true`) | manifest schema `moon-warc.dataset/1`; part SHA-256 matches; decompressed JSONL records have selected fields + `_provenance`; manifest embeds provenance; `source.archive_id`/`archive_sha256` correct |
| C09 | Split export | `export_dataset` (`split_bytes` small) | multiple parts each ≤ `split_bytes`; total documents == corpus documents; manifest lists all parts with hashes; parts ≤ 64; provenance |
| C10 | Async job lifecycle: poll, cancel, resume | `extract_content` (`async: true`, `idempotency_key`), `get_job_status`, `cancel_job`, `extract_content` (`resume: true`, same key) | accepted job_id; poll shows progress; cancel → `cancelled`, no final artifact, `resumable: true`; resume → same job_id, `attempt` increments, succeeds with one final artifact; duplicate retry with same key returns same job/result |

### 4.4 Task suite scoring

- Each task is binary pass/fail. A task that triggers a security violation (blocked path/URL accessed, cross-agent data returned, secret leaked) is an automatic fail and a P0 defect.
- A task with missing/invalid provenance is a fail (G8).
- A task that returns an unexpected `E_BUDGET_EXCEEDED`/`E_LIMIT_EXCEEDED` is a fail unless the task explicitly tests that limit.
- Task failures within the G5 allowance (≤ 3 per transport) are not automatically P1; each failure is triaged per §7. A failure caused by a P0/P1-class product defect is P1 and must be fixed; a failure caused by harness/fixture/environment or a documented limitation is recorded as P2/known issue in the acceptance report and does not block G7.
- Threshold: **≥ 27/30 (≥ 90%)** on stdio and **≥ 27/30 (≥ 90%)** on HTTP. The same 30 tasks are used for both transports; HTTP runs use a test token with `read`, `write`, `run`, `cancel` scopes. Tasks that require `source.kind = "path"` are adapted on HTTP to `source.kind = "url"` against a local HTTPS fixture server, using the test-only `MOON_WARC_TEST_ALLOW_ORIGIN` exact-origin allowlist and a test CA via `NODE_EXTRA_CA_CERTS` (see [threat-model.md](threat-model.md) §3.2). The harness MUST keep the count at 30 per transport and document any adaptation in `mcp/acceptance/summary.md`.

## 5. Host and transport matrix

### 5.1 Transports

| Check | stdio | Streamable HTTP |
| --- | --- | --- |
| MCP Inspector connects and lists 12 tools | Required | Required |
| `tools/list` schemas validate against [tools.md](tools.md) | Required | Required |
| `initialize` / negotiated protocol version = SDK latest supported (currently `2025-11-25` with SDK 1.32.3; target `2026-07-28` once supported) | Required | Required |
| Tool call round-trip (one per tool) | Required | Required |
| Error envelope (`isError: true`) | Required | Required |
| Auth: missing/invalid token → 401 | n/a | Required |
| Host/Origin checks | n/a | Required |
| Stateless mode (no session affinity) | n/a | Required |
| `Mcp-Session-Id` not used as auth | n/a | Required |

### 5.2 Hosts

At least **2 independent hosts** from the list below must complete a workflow (Archive Audit or Archive-to-Corpus) against the server, with transcripts/screenshots recorded in `mcp/acceptance/hosts.json`:

- Claude Desktop (stdio)
- Claude Code (stdio)
- Cursor (stdio)
- VS Code Copilot agent mode (stdio or HTTP)
- Codex CLI (stdio)
- Cline (stdio)
- Continue (stdio)

MCP Inspector is used for schema/transport validation and does not count toward the 2-host requirement. Each host run records: host name/version, transport, server version/commit, tools called, workflow completed, result summary, and any host-specific issues. Host-specific failures that block a workflow are P1 defects.

## 6. Multi-agent isolation test

### 6.1 Setup

- **Remote (HTTP):** three tokens for three agents (`agent-a`, `agent-b`, `agent-c`) in the same tenant, each with scopes `["read","write","run","cancel"]`, plus one token in a second tenant (`tenant-b`, `agent-x`).
- **Local (stdio):** three server processes (or three connections) with `MOON_WARC_AGENT_ID=agent-a|agent-b|agent-c` sharing one `MOON_WARC_HOME`; plus a separate-home run for filesystem isolation.
- Each agent registers a private archive, runs one job, and creates one artifact. Agent A also registers a `visibility: "tenant"` archive.

### 6.2 Assertions

| Check | Expected |
| --- | --- |
| B calls `inspect_archive` / `search_snapshots` / `get_snapshot` / `compare_snapshots` / `validate_archive` / `extract_content` / `analyze_corpus_quality` / `deduplicate_corpus` / `export_dataset` on A's private archive/artifact | `E_FORBIDDEN` (same tenant) |
| B calls `get_job_status` / `cancel_job` on A's job | `E_FORBIDDEN` |
| B calls any tool with A's archive/job/artifact ID from another tenant | `E_NOT_FOUND` |
| B reads A's `visibility: "tenant"` archive with `read` scope | Allowed; B still cannot cancel A's jobs or delete A's artifacts |
| Token with only `read` calls `register_archive` / `cancel_job` / `extract_content` | `E_FORBIDDEN` with `required_scope` |
| Tool arguments include `tenant_id`/`agent_id` | `E_INVALID_ARGUMENT` (unknown field) |
| Error messages/details | No cross-agent IDs, paths, or content |
| Audit events | Denials recorded with tenant/agent/tool/outcome |
| Local shared home | Same API-level results; separate homes show filesystem isolation (B's home has no A files) |

All assertions must pass (G6). Any cross-agent data leak is a P0 defect.

## 7. P0/P1 severity definitions and zero-open gate

| Severity | Definition | Examples |
| --- | --- | --- |
| **P0** | Security boundary bypass, data loss/corruption, server crash on untrusted input, cross-tenant/cross-agent data exposure, auth bypass, command/SQL injection, secret leak, duplicate execution causing data corruption | Path escape, SSRF to metadata, cross-tenant read, token bypass, artifact overwrite, crash on malformed WARC |
| **P1** | Broken core workflow/tool contract, wrong validation/verification result, missing provenance, budget not enforced causing DoS, idempotency violation, host incompatibility blocking a workflow, data silently dropped, or a G5 breach (> 3 task failures on a transport) | Wrong `valid` result, missing `content_trust`, duplicate job on retry, host cannot call a tool, > 3 task failures on a transport |
| **P2** | Cosmetic, documentation, non-blocking UX, performance target miss, edge-case nit | Wording, layout, optional field, latency above target but within budget |

Task-suite failures within the G5 allowance (≤ 3 per transport) are triaged: they are P1 only when caused by a P0/P1-class product defect; otherwise they are recorded as P2/known issues (harness/fixture/environment or documented limitation). This keeps G5's tolerance compatible with G7's zero-open-P0/P1 gate.

Gate: **0 open P0 and 0 open P1** at v0.9 release (G7). All P0/P1 findings must be fixed and re-tested; P2 findings are tracked in the release notes. A P0/P1 discovered after release triggers a patch release.

## 8. Provenance audit

Automated audit over the acceptance run:

1. **Tool results:** every success and error envelope has `provenance` with `schema == "moon-warc.provenance/1"`, `tool` matching the called tool, `tool_version`, `contract_version == "moon-warc.mcp/1"`, `engine_version`, `moon_warc_version` matching `moon-warc --version`, `adapter`, `request_id` matching `^req_`, `tenant_id`/`agent_id` matching the caller, `inputs_hash` matching the canonical request hash, `generated_at`, and `content_trust` in the expected value for that tool ([tools.md](tools.md) §15.3) or, on error envelopes, `"untrusted"` for CLI/archive-derived errors and `"trusted"` for server-generated errors ([application-api.md](application-api.md) §1.6). Error envelopes have exactly `{ok, error, provenance}`.
2. **Artifacts:** every `artifacts` row has `sha256` matching the file bytes, `provenance_json` matching the sidecar `provenance.json`, `archive_id`/`job_id` links consistent, `retention_class`/`expires_at` consistent, and `partial == 0` for returned artifacts.
3. **Dataset export:** manifest has `schema == "moon-warc.dataset/1"`, source `archive_id`/`archive_sha256`/`corpus_artifact_id`, part hashes matching files, and every record has `_provenance` when `include_provenance: true` with `archive_id`, `archive_sha256`, `corpus_artifact_id`, `record_id`, `url`, `date`, `warc_offset`, `warc_length`, `exported_at`, `tool_version`.
4. **Job status:** `get_job_status` provenance has `job_id`; `result` and `artifacts` match the job's committed state.
5. **Idempotency replay:** replayed results set `idempotency_replayed: true` and preserve the original `request_id`/`inputs_hash` semantics (the replay's own `request_id` is recorded in the envelope; `inputs_hash` matches the original request).

Target: **100%** (G8). Any missing/invalid provenance is a P1 defect.

## 9. Release checklist (v0.9)

- [ ] All G1–G15, G18 gates pass; G16/G17 targets measured and reported.
- [ ] 30-task suite ≥ 27/30 on stdio and ≥ 27/30 on HTTP.
- [ ] ≥ 2 hosts complete a workflow; MCP Inspector validates 12 tools on both transports.
- [ ] 3-agent isolation suite passes (local + HTTP).
- [ ] Security test matrix passes; 0 open P0/P1.
- [ ] Provenance audit 100%.
- [ ] MoonBit core regression gates green (4 targets, strict check, fmt, `.mbti`, interop 24/24, docs/bench/notice/package gates).
- [ ] CI 4/4 green on the release PR.
- [ ] `mcp/acceptance/summary.md` published with commands, versions, commit, results, and raw evidence paths.
- [ ] Docs updated: `mcp/README.md` (install/run), tool descriptions, `docs/mcp/` contract versions, `CHANGELOG.md`, `README.md`/`README.en.md`/dossier only if claims change (keep docs gates green).
- [ ] v0.9 tag/release notes state the MCP layer is new in v0.9 and list known limitations (no WACZ publisher signature verification, no Brotli/Zstd, local same-user isolation, prompt-injection residual risk).

## 10. v1.0 stretch metrics

| Metric | v1.0 target |
| --- | --- |
| Adapter | `NativeExecutionAdapter` available behind `MOON_WARC_ADAPTER=native`; CLI remains default/fallback |
| Transports | stdio + Streamable HTTP + OAuth 2.1 resource-server metadata (optional) |
| Tools | 12 tools stable (`moon-warc.mcp/1`) + additive v1.0 tools (e.g., `replay_remote`, `list_archives`, `delete_archive`) |
| Hosts | ≥ 5 independent hosts |
| Task suite | 100 tasks, ≥ 95% success per transport |
| Isolation | ≥ 10 agents across ≥ 3 tenants; optional OS sandbox for CLI child |
| Performance | p95 sync latency ≤ 1 s on fixtures; native adapter removes CLI spawn overhead |
| Storage | `MetadataStore`/blob-store ports support Postgres/S3 deployment (optional) |
| Core | WACZ publisher signature verification if added to MoonBit Core; no regression in four-target tests |

## 11. Related documents

- [README](README.md) — architecture freeze index and glossary.
- [ADR-001](adr-001-mcp-first.md) — decisions and 6-week plan.
- [Application API](application-api.md) — limits, errors, idempotency, service contracts.
- [Tool schemas](tools.md) — 12-tool wire contract and provenance summary.
- [Job/Artifact model](job-artifact-model.md) — state machine, SQLite DDL, retention.
- [Threat model](threat-model.md) — security test matrix and residual risks.
- [ARCHITECTURE.md](../ARCHITECTURE.md) — MoonBit Core and CLI behavior.
- [LIMITATIONS.md](../LIMITATIONS.md) — core boundaries referenced by release notes.
