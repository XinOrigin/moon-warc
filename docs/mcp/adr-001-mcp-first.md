# ADR-001: MCP-first architecture for moon-warc v0.9–v1.0

- **Status:** Accepted — Architecture Freeze (Week 1, 2026-12-24)
- **Deciders:** moon-warc maintainers (Captain + user strategy)
- **Supersedes:** none
- **Related:** [README](README.md) · [Application API](application-api.md) · [Tool schemas](tools.md) · [Job/Artifact model](job-artifact-model.md) · [Threat model](threat-model.md) · [Acceptance metrics](acceptance-metrics.md)

## 1. Context

`moon-warc` v0.8.8 is a pure-MoonBit, zero-external-dependency web-archive and LLM-corpus library with a real-file CLI (`inspect`, `validate`, `index`, `pack`, `verify`, `clean`, `replay`). It implements ISO 28500 WARC 1.0/1.1/0.17, multi-member `.warc.gz`, WACZ 1.1.1 packaging/verification, strict/compat validation with 40 diagnostic codes, CDXJ/CDX-11 indexes, Sans-IO HTTP 206 remote WACZ replay, and a FineWeb-inspired corpus cleaning and SimHash/MinHash deduplication engine. The library is Sans-IO and compiles to `wasm`, `wasm-gc`, `js`, and `native`; the CLI is the only package that performs filesystem and network I/O. See [ARCHITECTURE.md](../ARCHITECTURE.md) and [LIMITATIONS.md](../LIMITATIONS.md).

The v0.9–v1.0 strategy is to turn this library into **AI-native Web Archive & Data Infrastructure** with **MCP-first** distribution:

- AI agents and MCP hosts should be able to register, audit, search, replay, compare, clean, deduplicate, and export web archives through a small, typed, safe tool surface.
- The same capability must work **locally** (stdio, private files, zero setup) and **remotely** (Streamable HTTP, multi-tenant, authenticated).
- Long-running work must be durable and observable (jobs, cancellation, resume, idempotency), and every derived file must be traceable (artifacts + provenance).
- The MoonBit core must remain pure MoonBit and keep its four-target, zero-dependency guarantees.
- The December re-review context rewards a coherent, honest, verifiable increment over feature sprawl. The MCP layer is the v0.9 increment; the core stays the source of truth for archive semantics.

The user's formal plan fixes the high-level choices: TypeScript MCP SDK, local stdio + remote Streamable HTTP, MoonBit Core pure, CLI as phase-1 execution adapter, shared Engine/tool contracts, 3 workflows, 12 tools, Job/Artifact system, SQLite metadata, and security/multi-agent isolation. This ADR records the resulting architecture decisions and their consequences.

## 2. Decision summary

| ID | Decision | One-line rationale |
| --- | --- | --- |
| D1 | **MCP-first product surface** with 12 tools and 3 workflows | Agents get a typed, discoverable contract; the CLI stays for humans/CI and as the execution adapter |
| D2 | **TypeScript + official `@modelcontextprotocol/sdk`** for the MCP server and Engine | Official SDK, host compatibility, fast iteration; keeps MoonBit core pure |
| D3 | **stdio (local) + Streamable HTTP (remote; SDK-negotiated protocol revision, currently `2025-11-25`, target `2026-07-28`)** | Local privacy and zero setup; remote multi-tenant access; same tools on both |
| D4 | **CLI as phase-1 execution adapter** behind an `ExecutionAdapter` port | Reuses the proven MoonBit CLI now; isolates crashes; native adapter can replace it in v1.0 |
| D5 | **One shared Engine and tool contract** for local and remote | No drift between transports; one test suite; identity/transport are the only differences |
| D6 | **Job/Artifact model** with durable state, cancellation, resume, idempotency | Long archive/corpus work must survive retries, restarts, and agent concurrency |
| D7 | **SQLite metadata** (WAL, migrations) + content-addressed filesystem blobs/artifacts | Single-node durability with zero external services; simple backup and GC |
| D8 | **Explicit security boundary**: path jail, SSRF guard, budgets, tenant/agent isolation, bearer auth, prompt-injection labeling | Archive bytes and remote URLs are untrusted input; agents are not trusted to self-limit |
| D9 | **MoonBit Core stays pure MoonBit**; CLI additions are MoonBit | Preserves zero-dependency, four-target, browser/Wasm portability and the library's identity |
| D10 | **Versioned contracts** (`moon-warc.mcp/1`, `moon-warc.api/1`, `moon-warc.provenance/1`) | Additive evolution without breaking hosts or artifacts |

## 3. Decisions

### D1 — MCP-first product surface

**Decision.** The primary v0.9 integration surface is a Model Context Protocol server exposing exactly 12 tools:

`register_archive`, `inspect_archive`, `validate_archive`, `search_snapshots`, `get_snapshot`, `compare_snapshots`, `extract_content`, `analyze_corpus_quality`, `deduplicate_corpus`, `export_dataset`, `get_job_status`, `cancel_job`.

The tools compose into three workflows: **Archive Audit**, **Historical Change Analysis**, and **Archive-to-Corpus**. The CLI remains a first-class human/CI interface and is the phase-1 execution adapter; the MoonBit library remains the semantic core.

**Why.** MCP is the integration standard MCP hosts already speak. A small, typed tool set with structured results, jobs, artifacts, and provenance is more useful to agents than a large REST surface or raw CLI text. Freezing at 12 tools keeps the surface auditable and testable for the 30-task acceptance suite.

**Consequences.** Tool names, schemas, error codes, and envelope are frozen in [tools.md](tools.md). New capabilities in v0.9 must fit these 12 tools; additional tools require a contract version bump and an ADR amendment.

### D2 — TypeScript and the official MCP SDK

**Decision.** The MCP server, Engine, services, SQLite metadata layer, and tests are written in **TypeScript** (ESM, strict mode) on **Node.js ≥ 22.13** (CI pins Node 24 LTS), using the official **`@modelcontextprotocol/sdk`** package pinned to an exact version in `mcp/package.json` and the lockfile (currently `1.32.3`, which negotiates protocol revision `2025-11-25`). Input schemas are authored as Zod schemas that match the JSON Schema contracts in [tools.md](tools.md); tool results carry both `structuredContent` and a text fallback. SQLite is accessed through the built-in `node:sqlite` (`DatabaseSync`) behind a `MetadataStore` port; no native addon is required in the default install.

**Why.** The official TypeScript SDK is the reference implementation for MCP hosts and transports, supports stdio and Streamable HTTP, and keeps the server in the same language as the Engine and acceptance harness. `node:sqlite` avoids a native build dependency on user machines. The `MetadataStore` port keeps a `better-sqlite3` or Postgres swap possible later without touching services.

**Consequences.** The repository gains a second runtime (Node.js) for the `mcp/` workspace only. The MoonBit library packages do not depend on Node.js, npm, or TypeScript. Node 22.13+ is required for `node:sqlite`; the implementation must document this in `mcp/README.md` and fail fast with a clear message on older Node versions.

### D3 — Local stdio and remote Streamable HTTP

**Decision.** Two transports expose the same tool registry:

- **Local (stdio):** the MCP host spawns `moon-warc-mcp` as a child process; JSON-RPC runs over stdin/stdout; logs go to stderr only. The local process owns one `MOON_WARC_HOME` (default `~/.moon-warc`), one SQLite database, and one artifact store. Local filesystem paths are accepted only under configured roots.
- **Remote (Streamable HTTP):** a single `/mcp` endpoint implements the MCP Streamable HTTP transport for the protocol revision negotiated by the official SDK — currently `2025-11-25` with `@modelcontextprotocol/sdk` 1.32.3; `2026-07-28` is the target revision once the SDK supports it (POST for client requests, GET for server-to-client SSE when needed, DELETE for session termination; `Accept: application/json, text/event-stream`; `MCP-Protocol-Version` validated; `Mcp-Session-Id` optional). Every request requires a bearer token; identity (`tenant_id`, `agent_id`, scopes) comes from the token. The server is stateless with respect to tool semantics: `archive_id`, `job_id`, `artifact_id`, and `snapshot_id` are explicit arguments, so retries and horizontal scaling do not depend on session affinity. Local filesystem path sources are rejected on HTTP; remote registration uses SSRF-guarded HTTPS URLs.

**Why.** Local stdio gives privacy and zero-setup access to a user's own archives. Streamable HTTP gives a deployable multi-tenant service. Explicit IDs instead of session state make retries, reconnects, and multiple server replicas safe, and match the Job/Artifact model.

**Consequences.** Remote mode requires TLS termination (built-in or reverse proxy), token issuance/rotation, and Host/Origin validation. Local mode is not a security boundary against other processes running as the same OS user; strong local isolation requires separate `MOON_WARC_HOME` directories or remote mode with distinct tokens (see [threat-model.md](threat-model.md)).

### D4 — CLI as the phase-1 execution adapter

**Decision.** Engine talks to MoonBit Core through a single `ExecutionAdapter` port. Phase 1 ships `CliExecutionAdapter`, which spawns the `moon-warc` binary with an argv array (`shell: false`), `--json` output, and maps exit codes `0`/`1`/`2` to structured results and errors. The adapter is the only component that knows CLI argv and JSON shapes. v0.8.8 already provides `inspect`, `validate`, `index`, `clean`, and `replay`; v0.9 adds the CLI subcommands needed by the remaining tools (`extract`, `snapshot`, `dedup`, `quality`, `export`) as thin MoonBit wrappers over existing core APIs. `extract` is the adapter command for `extract_content` and defaults to `--dedup none`; `clean` remains the human/CI command with its v0.8.8 hybrid default. `compare_snapshots` diffing and `search_snapshots` JSONL-to-SQLite indexing are Engine orchestration over adapter outputs, not reimplementations of WARC parsing. v1.0 adds `NativeExecutionAdapter` (in-process MoonBit compiled to JS/Wasm or an N-API binding) behind the same port; adapter selection is `MOON_WARC_ADAPTER=cli|native` (default `cli` in v0.9).

**Why.** The CLI is already tested on native and js targets and isolates crashes, hangs, and memory spikes in a child process. It lets the MCP layer ship without waiting for MoonBit/Node FFI maturity, while keeping all archive semantics in MoonBit. The port prevents CLI details from leaking into services and makes the native adapter a drop-in later.

**Consequences.** Each adapter call pays process spawn and JSON serialization overhead; large outputs are written to files under the job temp directory rather than stdout. The CLI contract must be versioned and tested (`moon-warc --version`, JSON schema fixtures). The adapter must never use a shell, must pass `--` before positional paths, must cap stdout/stderr, and must kill the child process group on timeout or cancellation.

### D5 — Shared Engine and tool contract for local and remote

**Decision.** One `Engine` package, one service layer, one tool registry, one error taxonomy, one provenance format, and one Job/Artifact model serve both transports. Transport adapters only establish identity and pass a `ServiceContext { tenant_id, agent_id, scopes, request_id, transport }`. Differences are explicit and minimal:

| Concern | Local stdio | Remote Streamable HTTP |
| --- | --- | --- |
| Identity source | `MOON_WARC_AGENT_ID` / `MOON_WARC_TENANT_ID` (defaults `local`) | Bearer token claims (`tenant_id`, `agent_id`, `scopes`) |
| `source.kind = "path"` | Allowed under configured roots | Rejected (`E_FORBIDDEN`) |
| `source.kind = "url"` | Allowed with SSRF guard | Allowed with SSRF guard |
| Network listener | None | `/mcp` on `127.0.0.1` by default; TLS or trusted proxy for non-loopback |
| Storage | One `MOON_WARC_HOME` | Per-tenant namespaces in one `MOON_WARC_HOME` |

**Why.** Duplicating behavior per transport is the main source of drift and security gaps. A single Engine means a fix or test applies everywhere, and the acceptance suite can exercise the same 30 tasks over both transports.

**Consequences.** Services must never read transport-specific objects (no `req`/`res` in service signatures). Every authorization decision is made in the service layer from `ServiceContext`, not in tool handlers or transport middleware alone.

### D6 — Job and Artifact model

**Decision.** Potentially long operations (`validate_archive`, `extract_content`, `analyze_corpus_quality`, `deduplicate_corpus`, `export_dataset`) run as durable jobs. A tool call may wait up to `wait_seconds` (0–60, default 30) for completion; if the job is still running, the tool returns `status: "accepted"` with a `job_id`, and the client polls `get_job_status` or calls `cancel_job`. Jobs have:

- `job_<ULID>` IDs, a state machine (`queued → running → succeeded | failed | cancelling → cancelled | interrupted`), attempts (max 3), leases/heartbeats, progress, checkpoints, and structured errors.
- **Idempotency keys** scoped to `(tenant_id, agent_id, tool_name, key)` with a canonical request hash; same key + same hash returns the existing job/result, same key + different hash returns `E_IDEMPOTENCY_CONFLICT`.
- **Cancellation** (cooperative at record/phase boundaries, then child-process termination) and **resume** (`resume: true` with the same idempotency key resumes an `interrupted`, retryable `failed`, or explicitly resumed `cancelled` job from its last checkpoint while attempts remain).

Derived outputs are immutable **artifacts** (`art_<ULID>`) with kind, media type, encoding, size, SHA-256, storage key, retention class (`ephemeral` 24h, `standard` 30d, `pinned`), visibility, and provenance. Artifacts are written atomically (temp file + fsync + rename) and verified on read. Full details and SQLite DDL are in [job-artifact-model.md](job-artifact-model.md).

**Why.** Agents retry, disconnect, and run concurrently. Without durable jobs and idempotency, retries duplicate work and artifacts; without cancellation, a bad request can pin a worker for minutes; without artifacts, large outputs cannot fit in MCP tool results.

**Consequences.** Every job-capable tool must accept the common job options (`idempotency_key`, `async`, `wait_seconds`, `resume`). Tool results are capped at 256 KiB inline; larger outputs are artifacts referenced by ID. Job state and artifacts are tenant/agent-scoped and audited.

### D7 — SQLite metadata and filesystem storage

**Decision.** One SQLite 3 database per `MOON_WARC_HOME` (`metadata.sqlite3`) stores tenants, agents, tokens (hashed), archives, snapshot index rows, jobs, job attempts, artifacts, idempotency keys, blobs, and audit events. It runs in WAL mode with foreign keys, `busy_timeout = 5000`, `synchronous = NORMAL`, and versioned migrations. Archive bytes and artifacts live on the filesystem under `tenants/<tenant_id>/...`; archive blobs are content-addressed by SHA-256; artifacts are immutable per-artifact directories. SQLite is the queue: workers claim jobs with a single `BEGIN IMMEDIATE` transaction and a lease; expired leases become `interrupted` and are resumable.

**Why.** A single-node MCP server needs durability, transactions, and crash recovery without asking users to run Postgres or Redis. WAL mode supports multiple local MCP processes sharing one home. Content-addressed blobs deduplicate repeated registrations and make artifact integrity verifiable.

**Consequences.** SQLite's single-writer model bounds job throughput; default worker concurrency is 2 with per-agent/per-tenant caps. Multi-node deployment is out of scope for v0.9; the `MetadataStore` and blob-store ports keep a future Postgres/S3 backend possible. Backups are a consistent copy of `MOON_WARC_HOME` (SQLite online backup + files).

### D8 — Security boundary

**Decision.** The security boundary is specified in [threat-model.md](threat-model.md) and enforced in the service layer:

- **Filesystem:** local path sources must resolve (via `realpath`) inside configured roots; symlink escapes, `..`, NUL bytes, Windows drive letters, and UNC paths are rejected. Tool arguments never contain output paths; artifacts are written only under server-managed directories. WACZ/ZIP internal paths are validated by MoonBit Core.
- **Network:** URL sources are HTTPS-only (no `file:`, `data:`, `ftp:`, `gopher:`), DNS-resolved and IP-classified (loopback, private, link-local, CGNAT, ULA, multicast, unspecified, and IPv4-mapped IPv6 rejected), pinned to the validated IP for the connection, re-validated on every redirect (max 5), size- and time-capped. The same guard applies to remote replay.
- **Resources:** archive size, record count, decompressed bytes, job wall time, inline result size, artifact size, document counts, and concurrency are capped (see [application-api.md](application-api.md) §4). MoonBit Core's `ReaderLimits`/`RemoteSessionLimits` and cumulative decompression budgets remain the first line of defense.
- **Identity and isolation:** remote requests require bearer tokens with scopes; every query and mutation is scoped by `tenant_id` and checked against `agent_id` ownership/visibility. Cross-tenant access returns `E_NOT_FOUND`; same-tenant private access returns `E_FORBIDDEN`.
- **Duplicate execution:** idempotency keys, content-addressed archives, transactional job claims, and atomic artifact writes.
- **Prompt injection:** all archive-derived strings are untrusted data; results label `provenance.content_trust = "untrusted"` and tool descriptions instruct hosts not to follow instructions embedded in archive content. The server never executes archive content or auto-follows URLs found in it.
- **Remote access and DNS rebinding:** bearer auth on every HTTP request, loopback bind by default, `Host` allowlist and `Origin` validation, no wildcard CORS, request body cap, rate limits, and IP-pinned outbound connections.

**Why.** Web archives are attacker-controlled bytes, URLs are attacker-controlled network pointers, and multiple agents share one server. Each of these is a concrete, testable threat, not a theoretical concern.

**Consequences.** Some convenience features are intentionally restricted: remote clients cannot register local paths; local clients cannot read arbitrary files outside roots; URL fetching rejects private networks even when a user might want an intranet archive (an explicit operator allowlist can be added later, off by default). Security tests are part of the v0.9 release gate.

### D9 — MoonBit Core stays pure MoonBit

**Decision.** No Node.js, TypeScript, npm, or FFI dependency is added to the MoonBit library packages (`codec`, `gzip`, `zip`, `digest`, `header`, `http_payload`, `surt`, `cdxj`, `validate`, `pipeline`, `corpus`, root facade). CLI additions required by the adapter are written in MoonBit in `cmd/moon-warc` and reuse existing core APIs. The four-target test matrix (`wasm`, `wasm-gc`, `js`, `native`), strict check, `moon fmt --check`, `.mbti` stability, interop fixtures, and docs gates remain enforced by CI.

**Why.** Purity, zero dependencies, and four-target portability are the project's identity and its main differentiator in the MoonBit ecosystem. The MCP layer is an adapter/product surface, not a reason to compromise the core.

**Consequences.** New CLI subcommands (`extract`, `snapshot`, `dedup`, `quality`, `export`) must be implemented and tested in MoonBit before the corresponding tools can leave `E_NOT_IMPLEMENTED` in the CLI adapter. The MCP workspace has its own Node/TypeScript toolchain and CI job, separate from the MoonBit matrix.

### D10 — Versioned contracts and compatibility

**Decision.** The following independent version strings are embedded in results and artifacts:

- `moon-warc.mcp/1` — tool names, input/output schemas, envelope, error codes.
- `moon-warc.api/1` — service method contracts and `ServiceContext`.
- `moon-warc.jobs/1` — Job/Artifact data model: IDs, state machine, cancellation/resume/idempotency, artifact storage layout, retention, SQLite schema.
- `moon-warc.provenance/1` — provenance object.
- `moon-warc.dataset/1` — dataset manifest.
- `moon-warc.dedup/1` — dedup report (all clusters, counts, thresholds, provenance).
- `moon-warc.checkpoint/1` — job checkpoint.

Additive optional fields are minor changes. Removing/renaming fields, changing defaults, or changing error semantics requires a major version bump and an ADR amendment. The server reports `moon_warc_version` from the CLI/library and `source_commit` from build metadata in every provenance object.

**Error-envelope `content_trust` note.** On error envelopes (`ok: false`), `provenance.content_trust` is `"untrusted"` when the error originates from the CLI adapter or archive-derived content (e.g. `E_ADAPTER_ERROR`, `E_ARCHIVE_CORRUPT`, or any error message/details carrying CLI/archive-derived text), and `"trusted"` for server-generated errors (validation, auth, limits, not found, idempotency, etc.). Error envelopes never use `"mixed"`.

**Why.** MCP hosts cache tool schemas; artifacts outlive server versions; acceptance evidence must be reproducible. Explicit versions make compatibility checkable.

**Consequences.** Schema changes require updating [tools.md](tools.md), fixtures, and contract tests in the same PR. Artifacts record the contract and engine versions that produced them.

## 4. Alternatives considered

| Alternative | Why rejected |
| --- | --- |
| **MCP server in MoonBit** | No mature official MCP SDK in MoonBit; host compatibility, Streamable HTTP, auth, and JSON Schema tooling would be built from scratch and delay v0.9. Keeps core pure by putting the server in TypeScript instead. |
| **Python MCP server (FastMCP)** | Viable technically, but splits the product across three runtimes and diverges from the user's chosen official TypeScript SDK; Node.js is also the natural host for MCP client tooling and acceptance tests. |
| **REST/OpenAPI first, MCP later** | Agents consume MCP natively; a REST API would duplicate the surface and delay the AI-native story. The Application API remains transport-neutral, so a REST facade can be added later without changing services. |
| **CLI-only integration (no MCP server)** | No structured schemas, jobs, artifacts, provenance, pagination, or isolation; poor agent ergonomics and no remote multi-tenant path. |
| **In-process FFI/native adapter first** | MoonBit JS/Wasm interop and N-API packaging are not yet as stable as the CLI; a crash in native code would take down the server. CLI adapter ships now; native adapter is a v1.0 optimization behind the same port. |
| **Postgres + Redis queue** | Operational burden for a local-first tool; SQLite WAL + transactional job claims cover single-node v0.9. Ports keep a future swap open. |
| **Session-stateful HTTP** | Breaks retries, reconnects, and horizontal scaling; explicit IDs in tool arguments are simpler and match the Job/Artifact model. |
| **Remote-first hosted service** | Local stdio is private, zero-setup, and works offline; remote mode reuses the same Engine once local is solid. |
| **More than 12 tools in v0.9** | Larger surface slows acceptance and increases prompt/tool-selection errors; 12 tools cover the 3 workflows. Additional tools (e.g., `replay_remote`, `list_archives`, `delete_archive`) are v1.0 candidates. |

## 5. Consequences and risks

### Positive

- One typed contract reaches every MCP host; local and remote behavior cannot drift.
- MoonBit Core remains pure, portable, and independently testable; the CLI is reused rather than rewritten.
- Jobs, artifacts, idempotency, and provenance make agent workflows retry-safe and auditable.
- SQLite + filesystem storage keeps local installs trivial and remote deployments single-binary-friendly.
- Security controls are explicit, testable, and tied to release gates.

### Negative and mitigations

| Risk | Impact | Mitigation |
| --- | --- | --- |
| Second runtime (Node.js) in the repo | Toolchain and CI complexity | Separate `mcp/` workspace and CI job; MoonBit CI unchanged; Node pinned in CI and documented |
| CLI spawn + JSON overhead | Latency on small calls | Keep sync tools fast; write large outputs to files; native adapter in v1.0; measure p95 in acceptance |
| CLI subcommands not yet implemented | Some tools return `E_NOT_IMPLEMENTED` early in v0.9 | Track `snapshot`, `dedup`, `quality`, `export` as v0.9 CLI deliverables; adapter contract tests gate tool readiness |
| SQLite single-writer contention | Job throughput ceiling | WAL, short transactions, `busy_timeout`, worker concurrency 2, per-agent/tenant caps; queue port for future backends |
| Prompt injection through archive content | Agent may be manipulated | Untrusted-content labeling, no auto-following URLs, least-privilege scopes, human approval for mutating/remote actions, injection tests |
| Local same-user isolation | Another local process can read the home directory | Documented residual risk; separate `MOON_WARC_HOME` per agent or remote tokens for strong isolation; `0700`/`0600` permissions |
| Node 22.13+ requirement | Older user machines fail | Fail fast with clear message; document in `mcp/README.md`; CI matrix pins Node 24 |
| Contract drift between docs and code | Host breakage | JSON Schema fixtures + contract tests; version strings in provenance; docs gates in CI |

## 6. Compliance with existing project constraints

- **No code changes in this freeze PR.** Only files under `docs/mcp/` are added.
- **MoonBit gates unchanged.** The library still targets `wasm`, `wasm-gc`, `js`, `native`; CI's strict check, four-target tests, fmt/`.mbti`, interop, bench, NOTICE, package, and docs gates remain in force.
- **Docs gates.** All relative links in this directory resolve; no root README/dossier size or numeric-claim rules are affected.
- **Honest claims.** The MCP server, Engine, jobs, artifacts, and remote transport are v0.9 deliverables, not v0.8.8 features. v0.8.8 remains the stable baseline. Core limitations in [LIMITATIONS.md](../LIMITATIONS.md) still apply.

## 7. Implementation plan (6 weeks, 5 workgroups)

| Week | Milestone | Workgroups |
| --- | --- | --- |
| 1 | **Architecture Freeze** (this directory) + P0 MCP Foundation Spike (stdio server, `inspect_archive` + `validate_archive` via CLI, MCP Inspector + 2 hosts, error/permission/exit handling, WACZ audit demo) | W1, W2, W5 |
| 2 | Engine skeleton, `ExecutionAdapter` + `CliExecutionAdapter`, SQLite schema/migrations, `register_archive` / `inspect_archive` / `validate_archive` / `search_snapshots` / `get_snapshot` / `compare_snapshots` | W1, W2, W3 |
| 3 | Job Service (queue, leases, cancel, resume, idempotency), Artifact Service (atomic writes, retention, GC), `get_job_status` / `cancel_job`, CLI `extract`/`snapshot`/`dedup`/`quality`/`export` | W2, W3 |
| 4 | Corpus workflow: `extract_content`, `analyze_corpus_quality`, `deduplicate_corpus`, `export_dataset`; 3 workflows end-to-end | W2, W5 |
| 5 | Streamable HTTP transport, bearer auth, tenant/agent isolation, SSRF/path-jail/budget hardening, 3-agent isolation tests | W1, W4 |
| 6 | 30-task acceptance suite, security test report, provenance audit, docs/CI green, v0.9 release | W4, W5 |

Workgroups:

- **W1 — MCP Server & Transports:** SDK integration, tool registry, stdio, Streamable HTTP, host compatibility, MCP Inspector.
- **W2 — Engine & CLI Adapter:** `ExecutionAdapter`, CLI subcommands, JSON contract fixtures, error/exit mapping, process safety.
- **W3 — Job/Artifact & Metadata:** SQLite schema/migrations, queue/leases, cancellation/resume, idempotency, artifact store, retention/GC.
- **W4 — Security & Multi-Agent Isolation:** path jail, SSRF/DNS pinning, budgets, bearer auth, tenant/agent checks, threat-model tests.
- **W5 — Workflows, Acceptance & Docs:** 3 workflow recipes, 30-task suite, provenance audit, acceptance report, docs sync.

## 8. Follow-ups

- Implement the `mcp/` workspace and CI job (Node 24, typecheck, unit/contract/security tests, MCP Inspector smoke).
- Add v0.9 CLI subcommands (`extract`, `snapshot`, `dedup`, `quality`, `export`) in MoonBit with JSON contract fixtures.
- Publish the 30-task acceptance suite and evidence format described in [acceptance-metrics.md](acceptance-metrics.md).
- Revisit v1.0 candidates: `NativeExecutionAdapter`, OAuth 2.1 resource-server metadata, remote replay tool, artifact resources, Postgres/S3 ports, multi-node workers.
