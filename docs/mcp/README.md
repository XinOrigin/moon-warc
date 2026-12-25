# moon-warc MCP Architecture Freeze (v0.9–v1.0)

Status: **v0.9.0 implementation + release prep (2026-12-25)**  
Scope: `XinOrigin/moon-warc` v0.9–v1.0, AI-native Web Archive & Data Infrastructure, MCP-first.  
Baseline: v0.8.8 (`309858d`) stable library + CLI; v0.9.0 implementation on `main` at `48446d2` (12 tools, stdio + Streamable HTTP, durable jobs/artifacts, 30/30 stdio acceptance; evidence JSONs captured at `a1ed1d3`–`d73316b`, `defects.json` and `summary.md` regenerated at `48446d2`).  
Contract version: `moon-warc.mcp/1` · API version: `moon-warc.api/1` · Job/Artifact schema: `moon-warc.jobs/1` · Provenance schema: `moon-warc.provenance/1`.

This directory is the normative architecture freeze for the MCP product line. It contains no code changes; implementation workstreams consume these contracts. Every relative link in this directory resolves to an existing file in the repository.

## 0. v0.9.0 implementation status

- **Delivered**: 12/12 tools over stdio and Streamable HTTP; SQLite metadata (WAL, migrations); durable job worker (leases, heartbeat, cancel/resume, idempotency, reaper); immutable artifacts with SHA-256 verification and provenance sidecars; bearer auth, Host/Origin allowlists, rate limits, quotas, audit rows, and 3-agent isolation; CLI v0.9 subcommands (`snapshot`, `dedup`, `quality`, `export`, `extract`, `index --format jsonl` with logical WARC offsets).
- **Evidence**: `mcp/acceptance/summary.json` — 30/30 stdio acceptance (0 failed, 0 pending); HTTP 30/30 evidence committed in `mcp/acceptance/http/` (PR #78); `mcp/acceptance/{latency,throughput,core-regression,defects,hosts}.json` — G16/G17/G13/G7/G2 evidence; defects 136 triaged / 131 fixed / 5 open P2 (0 open P0/P1); real-world smoke 906 cases / 0 mismatches ([real-world-smoke.md](../../mcp/acceptance/real-world-smoke.md)); MCP tests 202/202 (the `suite` totals in [security.json](../../mcp/acceptance/security.json) postdate the G1 transport run).
- **Gate status**: The [G18 report](../../mcp/acceptance/summary.md#gate-summary) records **16/16 blocking gates passed** (G1–G15 and G18) and **2/2 targets met** (G16 and G17). G2 passed with 3 independent hosts (minimum 2). Raw JSON-RPC and official SDK clients count only as protocol validators.
- **Version note**: `moon.mod`, `mcp/package.json`, core `library_version()`, and sample archive headers are `0.9.0` (CLI `--version` reports `moon-warc 0.9.0`).

## 1. What is frozen

| # | Document | What it freezes |
| --- | --- | --- |
| 1 | [ADR-001: MCP-first architecture](adr-001-mcp-first.md) | Strategy, TypeScript MCP SDK, stdio + Streamable HTTP, CLI as phase-1 execution adapter, shared Engine/contract, Job/Artifact model, SQLite metadata, security boundary |
| 2 | [Application API contract](application-api.md) | Archive, Search, Replay, Corpus, Job, and Artifact services: inputs, outputs, error codes, resource budgets, idempotency |
| 3 | [MCP tool schemas](tools.md) | The 12 tools: parameters, returns, error codes, pagination, size limits, provenance, annotations |
| 4 | [Job and Artifact data model](job-artifact-model.md) | Job ID, state machine, cancellation, resume, idempotency keys; Artifact ID, storage layout, retention policy; SQLite schema |
| 5 | [Threat model](threat-model.md) | Arbitrary file read, SSRF, malicious WARC/compression bombs, multi-agent privilege escalation, duplicate execution, prompt injection, unauthorized remote access, DNS rebinding, and controls |
| 6 | [Acceptance metrics](acceptance-metrics.md) | v0.9 release gates: stdio + HTTP, ≥2 hosts, 12 tools, 3 workflows, 30 tasks ≥90%, 3-agent isolation, P0/P1 zero, provenance |

## 2. Product shape in one diagram

```mermaid
flowchart LR
  subgraph Hosts["MCP hosts / agents"]
    H1["Local host (stdio)"]
    H2["Remote agent (HTTP)"]
  end

  subgraph Server["moon-warc MCP server (TypeScript, @modelcontextprotocol/sdk)"]
    T1["stdio transport"]
    T2["Streamable HTTP transport"]
    AUTH["Auth + tenant/agent identity"]
    TOOLS["12 tool handlers"]
    ENGINE["Engine (shared local + remote)"]
    SVC["Archive · Search · Replay · Corpus · Job · Artifact services"]
    META["SQLite metadata + idempotency + audit"]
    ART["Artifact store (immutable, content-addressed)"]
    ADAPTER["ExecutionAdapter"]
  end

  subgraph Core["MoonBit Core (pure MoonBit, zero external deps)"]
    CLI["moon-warc CLI (phase-1 adapter)"]
    LIB["WARC · gzip · ZIP/WACZ · validate · CDXJ · corpus · replay"]
  end

  H1 --> T1 --> TOOLS
  H2 --> T2 --> AUTH --> TOOLS
  TOOLS --> ENGINE --> SVC
  SVC --> META
  SVC --> ART
  SVC --> ADAPTER
  ADAPTER -->|"argv + --json, no shell"| CLI --> LIB
```

Local and remote share the same Engine, services, tool schemas, error taxonomy, Job/Artifact model, and provenance format. They differ only in transport, identity source, whether local filesystem paths are accepted, and network policy.

## 3. The 12 tools

| # | Tool | Kind | Primary workflow |
| --- | --- | --- | --- |
| 1 | `register_archive` | sync, mutating | all |
| 2 | `inspect_archive` | sync, read-only | Archive Audit |
| 3 | `validate_archive` | job-capable | Archive Audit |
| 4 | `search_snapshots` | sync, read-only, paginated | Historical Change Analysis |
| 5 | `get_snapshot` | sync, read-only | Historical Change Analysis |
| 6 | `compare_snapshots` | sync, read-only | Historical Change Analysis |
| 7 | `extract_content` | job-capable | Archive-to-Corpus |
| 8 | `analyze_corpus_quality` | job-capable | Archive-to-Corpus |
| 9 | `deduplicate_corpus` | job-capable | Archive-to-Corpus |
| 10 | `export_dataset` | job-capable | Archive-to-Corpus |
| 11 | `get_job_status` | sync, read-only | all job-capable tools |
| 12 | `cancel_job` | sync, mutating | all job-capable tools |

The three end-to-end workflows are:

1. **Archive Audit** — `register_archive` → `inspect_archive` → `validate_archive` → optional `search_snapshots` / `get_snapshot` spot checks.
2. **Historical Change Analysis** — `register_archive` → `search_snapshots` → `get_snapshot` (left/right) → `compare_snapshots`.
3. **Archive-to-Corpus** — `register_archive` → `extract_content` → `analyze_corpus_quality` → `deduplicate_corpus` → `export_dataset`, with `get_job_status` / `cancel_job` for long jobs.

## 4. Non-negotiable constraints

- **MoonBit Core stays pure MoonBit.** No Node.js, TypeScript, or FFI dependency is added to the library packages. The MCP server and Engine live in a new `mcp/` workspace; the CLI remains the phase-1 execution adapter.
- **One contract, two transports.** stdio (local) and Streamable HTTP (remote) expose the same 12 tools and the same Application API. The server negotiates the MCP protocol revision supported by the official SDK (currently `2025-11-25` with `@modelcontextprotocol/sdk` 1.32.3); `2026-07-28` is the target revision once the SDK supports it. State is addressed by explicit `archive_id`, `job_id`, `artifact_id`, and `snapshot_id` values, never by transport session state.
- **Jobs and artifacts are first-class.** Long operations return a `job_id`; results and derived files are immutable artifacts with SHA-256, provenance, retention class, and tenant/agent ownership.
- **SQLite is the only metadata store in v0.9.** WAL mode, versioned migrations, no external database or queue service.
- **Security is a release gate, not a follow-up.** Path jail, SSRF guard, resource budgets, tenant/agent isolation, idempotency, prompt-injection labeling, bearer auth, and DNS-rebinding defenses are specified in [threat-model.md](threat-model.md) and measured in [acceptance-metrics.md](acceptance-metrics.md).
- **No overclaiming.** v0.9.0 ships the MCP layer (12 tools, stdio + HTTP, jobs/artifacts) with 30/30 stdio acceptance; HTTP 30/30 evidence is committed in `mcp/acceptance/http/`. G2 (3 independent hosts), G8–G12 and G15 all passed. Known core boundaries in [LIMITATIONS.md](../LIMITATIONS.md) still apply (no WACZ publisher signature verification, no Brotli/Zstd, no distributed processing, no HTML/JS rewriting).

## 5. Reading order

1. [ADR-001](adr-001-mcp-first.md) — why MCP-first, why TypeScript, why CLI-as-adapter, what is shared.
2. [Application API](application-api.md) — the six services, error taxonomy, budgets, idempotency, provenance.
3. [Tool schemas](tools.md) — the exact 12-tool wire contract.
4. [Job/Artifact model](job-artifact-model.md) — IDs, state machine, SQLite DDL, storage layout, retention.
5. [Threat model](threat-model.md) — threats, controls, verification tests, residual risks.
6. [Acceptance metrics](acceptance-metrics.md) — v0.9 release gates and the 30-task suite.

## 6. Glossary

| Term | Meaning |
| --- | --- |
| **Archive** | An immutable registered `.warc`, `.warc.gz`, or `.wacz` blob plus metadata; identified by `arc_<ULID>`. |
| **Snapshot** | One indexed WARC record (typically an HTTP `response` or `revisit`) inside an archive; identified by `snap_<26-char Crockford Base32>` derived deterministically from `archive_id`, `offset`, and `length`. |
| **Job** | A durable unit of asynchronous work with a state machine, lease, checkpoint, cancellation, resume, and idempotency key; identified by `job_<ULID>`. |
| **Artifact** | An immutable derived file (validation report, CDXJ index, corpus JSONL, quality report, dedup report, dataset part, manifest) with SHA-256, provenance, retention class, and ownership; identified by `art_<ULID>`. |
| **Engine** | The TypeScript orchestration layer shared by local and remote transports. It owns services, jobs, artifacts, metadata, and the `ExecutionAdapter` port. |
| **ExecutionAdapter** | The port between Engine and MoonBit Core. Phase 1 is `CliExecutionAdapter` (spawns `moon-warc`); v1.0 adds `NativeExecutionAdapter`. |
| **Provenance** | The structured record of tool, versions, request hash, inputs, archive/snapshot/job/artifact IDs, timestamp, and content trust attached to every result and artifact. |
| **Tenant / Agent** | `tenant_id` is the security boundary; `agent_id` is the ownership and attribution boundary inside a tenant. Both come from the transport identity, never from tool arguments. |

## 7. Versioning and change control

- `moon-warc.mcp/1` covers the 12 tool names, input/output schemas, error codes, and envelope. Additive optional fields are minor changes; removing or renaming fields, changing defaults, or changing error semantics requires `moon-warc.mcp/2`.
- `moon-warc.jobs/1` covers the Job/Artifact data model: IDs, job state machine, cancellation/resume/idempotency, artifact storage layout, retention, and SQLite schema.
- `moon-warc.provenance/1`, `moon-warc.dataset/1`, `moon-warc.dedup/1`, and `moon-warc.checkpoint/1` are versioned independently and embedded in every artifact that uses them.
- Changes to this freeze require an ADR amendment in `docs/mcp/` and an update to [acceptance-metrics.md](acceptance-metrics.md) when a gate changes.
- The v0.9 implementation must keep the MoonBit library gates green: four-target tests, strict check, `moon fmt --check`, `.mbti` stability, interop fixtures, and the docs gates in [check_docs.py](../../tools/gates/check_docs.py).

## 8. 摘要（中文）

本目录是 moon-warc v0.9–v1.0 的 **契约冻结 + v0.9.0 实现状态**：以 MCP 为第一产品界面，TypeScript 官方 MCP SDK 实现服务端，本地 stdio 与远程 Streamable HTTP 共用同一套 Engine、Application API 与 12 个工具契约；MoonBit Core 保持纯 MoonBit，第一阶段由 `moon-warc` CLI 作为执行适配器；长任务统一进入 Job/Artifact 模型（SQLite 元数据、幂等键、取消/恢复、不可变 Artifact 与 provenance）；安全边界覆盖路径越权、SSRF、恶意归档/压缩炸弹、多 Agent 越权、重复执行、Prompt Injection、未授权远程访问与 DNS rebinding；验收指标覆盖 stdio+HTTP、≥2 个宿主、12 工具、3 个工作流、30 任务 ≥90%、3 Agent 隔离、P0/P1 清零与 provenance 全覆盖。v0.9.0 已交付 12 工具、stdio + HTTP、Job/Artifact，stdio 和 HTTP 各通过 30/30 项验收任务。G2 已通过（3 个独立宿主，要求至少 2 个），G8–G12 和 G15 均已通过，G16/G17/G13/G7 证据见 `mcp/acceptance/`。
