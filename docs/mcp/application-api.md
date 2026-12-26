# Application API Contract (`moon-warc.api/1`)

Status: **Architecture Freeze — Week 1**  
Scope: internal TypeScript contract between the MCP tool handlers and the Engine services. Local stdio and remote Streamable HTTP call the same services with the same inputs, outputs, error codes, budgets, and idempotency rules.  
Related: [ADR-001](adr-001-mcp-first.md) · [Tool schemas](tools.md) · [Job/Artifact model](job-artifact-model.md) · [Threat model](threat-model.md) · [Acceptance metrics](acceptance-metrics.md)

Normative keywords **MUST**, **MUST NOT**, **SHOULD**, **MAY** follow RFC 2119. TypeScript notation is used for precision; JSON on the wire uses `snake_case` field names.

## 1. Conventions

### 1.1 Service context

Every service method takes a `ServiceContext` as its last argument. Services MUST NOT read transport request/response objects.

```ts
type Scope = "read" | "write" | "run" | "cancel" | "admin";

interface ServiceContext {
  tenant_id: string;        // ^[a-z0-9][a-z0-9_-]{1,63}$; local default "local"
  agent_id: string;         // ^[a-z0-9][a-z0-9_-]{1,63}$; local default "local"
  scopes: Scope[];          // from local config or bearer token claims
  request_id: string;       // req_<ULID>, generated per tool call
  transport: "stdio" | "http";
  deadline_ms?: number;     // optional wall-clock deadline for sync calls
  signal?: AbortSignal;     // cancellation signal for sync calls
}
```

Identity rules:

- `tenant_id` and `agent_id` MUST come from the transport identity (local config/env or token claims). Tool arguments MUST NOT be able to set or override them.
- A recognized tool call that includes `tenant_id` or `agent_id` in its arguments or call parameters is returned as an `E_INVALID_ARGUMENT` tool error envelope with provenance. The transport identity remains authoritative.
- Local stdio defaults: `tenant_id = "local"`, `agent_id = "local"`, scopes `["read","write","run","cancel"]`. `MOON_WARC_TENANT_ID` and `MOON_WARC_AGENT_ID` may override them.
- Remote HTTP: token claims provide `tenant_id`, `agent_id`, `scopes`, `token_id`, `expires_at`. A token MUST belong to exactly one tenant and one agent.
- `admin` scope is reserved for administrative APIs/CLI and is not required by any of the 12 tools.

### 1.2 Results and errors

Service methods return domain values or throw `AppError`. Tool handlers wrap both into the tool envelope defined in [tools.md](tools.md) §2.

```ts
type ErrorCode =
  | "E_INVALID_ARGUMENT" | "E_NOT_FOUND" | "E_FORBIDDEN" | "E_UNAUTHENTICATED"
  | "E_PATH_OUTSIDE_ROOT" | "E_PATH_NOT_FOUND" | "E_UNSUPPORTED_FORMAT"
  | "E_ARCHIVE_CORRUPT" | "E_VALIDATION_FAILED"
  | "E_LIMIT_EXCEEDED" | "E_BUDGET_EXCEEDED"
  | "E_IDEMPOTENCY_CONFLICT" | "E_CONFLICT"
  | "E_JOB_NOT_CANCELLABLE" | "E_JOB_NOT_RESUMABLE"
  | "E_ARTIFACT_EXPIRED" | "E_ARTIFACT_CORRUPT"
  | "E_NETWORK_BLOCKED" | "E_UPSTREAM_TIMEOUT" | "E_UPSTREAM_ERROR"
  | "E_RATE_LIMITED" | "E_ADAPTER_ERROR" | "E_NOT_IMPLEMENTED" | "E_INTERNAL";

class AppError extends Error {
  code: ErrorCode;
  retryable: boolean;
  details?: Record<string, unknown>;
  http_status?: number; // transport hint only; tool errors still use HTTP 200 + isError
}
```

Rules:

- Domain failures MUST be reported as `AppError` with a code from the table in §3. Services MUST NOT throw raw strings or Node errors across the service boundary.
- `validate_archive` reports an invalid archive as a successful result with `valid: false` and diagnostics, not as an error. `E_ARCHIVE_CORRUPT` is for operations that require a parseable archive (inspect, search, snapshot extraction, corpus extraction) or for adapter failures that prevent producing a report.
- `E_NOT_FOUND` is returned for resources that do not exist **or are not visible to the caller across tenants**, so cross-tenant probing cannot distinguish "missing" from "forbidden". Same-tenant access to another agent's private resource returns `E_FORBIDDEN`.
- Error messages MUST NOT include secrets, bearer tokens, absolute host paths outside the caller's roots, or raw archive bytes. `details` MUST be JSON-serializable and bounded (≤ 4 KiB serialized).

### 1.3 IDs and timestamps

| ID | Format | Notes |
| --- | --- | --- |
| `archive_id` | `arc_<ULID>` | 26-char uppercase Crockford Base32 ULID; regex `^arc_[0-9A-HJKMNP-TV-Z]{26}$` |
| `job_id` | `job_<ULID>` | Same ULID format |
| `artifact_id` | `art_<ULID>` | Same ULID format |
| `request_id` | `req_<ULID>` | Generated per tool call |
| `snapshot_id` | `snap_<26-char Crockford Base32>` | Deterministic: first 16 bytes of `SHA-256(archive_id + "\0" + logical_offset + "\0" + length)`, encoded as 26-char uppercase Crockford Base32 (most-significant 5-bit groups first; final group padded with 2 zero bits); `logical_offset`/`length` are logical (decompressed) WARC stream coordinates |
| `cluster_id` | `clu_<26-char Crockford Base32>` | Deterministic: first 16 bytes of `SHA-256(kept_record_id)`, same encoding |
| `tenant_id`, `agent_id` | `^[a-z0-9][a-z0-9_-]{1,63}$` | Local defaults `local` |

- Metadata timestamps are ISO 8601 UTC with milliseconds: `YYYY-MM-DDTHH:MM:SS.sssZ`.
- WARC/CDXJ timestamps are digit strings of 4–17 characters (`YYYY` … `YYYYMMDDhhmmss` or 17-digit milliseconds). Range filters `from`/`to` accept 4–17 digits; `from` is inclusive and `to` is inclusive (a short `to` expands to the end of its period, e.g. `to=2026` means `20261231235959999`).
- SHA-256 values are lowercase hex prefixed with `sha256:` (e.g. `sha256:49798bfa...`). WARC digests keep their native algorithm prefix (`sha1:`, `sha256:`, `md5:`) when reported as `digest`.

### 1.4 Pagination

All list endpoints use opaque keyset cursors:

```ts
interface Page<T> {
  items: T[];
  next_cursor: string | null; // null when no more items
  has_more: boolean;
  total_estimate: number | null;
}
```

- `cursor` is base64url-encoded JSON `{ "v": 1, ... }`; clients MUST treat it as opaque.
- A cursor is bound to the query parameters and `archive_id`/`job_id` that produced it. Reusing a cursor with different filters returns `E_INVALID_ARGUMENT`.
- Invalid, malformed, or version-mismatched cursors return `E_INVALID_ARGUMENT`.
- `limit` defaults and maxima are defined per method in §6 and in [tools.md](tools.md).

### 1.5 Job options

Job-capable methods accept `JobOptions`:

```ts
interface JobOptions {
  idempotency_key?: string; // 16–128 chars, ^[A-Za-z0-9._:-]+$
  async?: boolean;          // default false; true is equivalent to wait_seconds = 0
  wait_seconds?: number;    // 0–60, default 30; 0 returns immediately with a job handle
  resume?: boolean;         // default false; requires idempotency_key
}
```

A job-capable method returns:

```ts
type JobSubmission<T> =
  | { status: "completed"; result: T; job_id: string }
  | { status: "accepted"; job: JobHandle };

interface JobHandle {
  job_id: string;
  state: "queued" | "running" | "cancelling" | "interrupted";
  progress: Progress;
  poll_after_ms: number; // 250–5000, default 1000
  poll_tool: "get_job_status";
}
```

- If the job finishes within `wait_seconds`, the method returns `status: "completed"` with the domain result and the `job_id`.
- Otherwise it returns `status: "accepted"` with a `JobHandle`; the job continues in the background and is observable via `get_job_status`.
- `async: true` forces immediate return (`wait_seconds` treated as 0).
- `resume: true` without `idempotency_key` returns `E_INVALID_ARGUMENT`.
- `wait_seconds` and `async` are control fields: they do not affect the request hash or idempotency identity.

### 1.6 Provenance

Every tool result and every artifact carries a provenance object:

```ts
interface Provenance {
  schema: "moon-warc.provenance/1";
  tool: string;                 // tool name, e.g. "validate_archive"
  tool_version: string;         // MCP server version, e.g. "0.9.0"
  contract_version: "moon-warc.mcp/1";
  engine_version: string;       // Engine version
  moon_warc_version: string;    // from `moon-warc --version` / library_version()
  adapter: "cli" | "native";
  request_id: string;           // req_<ULID>
  tenant_id: string;
  agent_id: string;
  archive_id?: string;
  archive_sha256?: string;
  snapshot_ids?: string[];
  job_id?: string;
  artifact_ids?: string[];
  inputs_hash: string;          // "sha256:<hex>" of canonical semantic inputs
  generated_at: string;         // ISO 8601 UTC
  source_commit?: string;       // build-time git commit, if available
  content_trust: "trusted" | "mixed" | "untrusted";
  idempotency_replayed?: boolean;
  warnings?: Array<{ code: string; message: string }>;
}
```

Rules:

- `content_trust` is `"untrusted"` when the result contains any string derived from archive bytes (URLs, titles, headers, extracted text, diagnostics messages, snapshot bodies), `"mixed"` when archive-derived strings are combined with server metadata (e.g. job status with an archive-derived error message, `register_archive` with a user/URL-derived title), and `"trusted"` for pure server metadata.
- On error envelopes (`ok: false`), `content_trust` is `"untrusted"` when the error originates from the CLI adapter or archive-derived content (e.g. `E_ADAPTER_ERROR`, `E_ARCHIVE_CORRUPT`, or any error message/details carrying CLI/archive-derived text), and `"trusted"` for server-generated errors (validation, auth, limits, not found, idempotency, etc.); error envelopes never use `"mixed"`.
- `inputs_hash` is the canonical request hash defined in §5.2, computed over the semantic arguments only (excluding `idempotency_key`, `async`, `wait_seconds`, `resume`).
- Artifacts store provenance both in the SQLite `artifacts.provenance_json` column and in a sidecar `provenance.json` next to the artifact file.
- `provenance` MUST be present on every success and error envelope; on errors, fields that are not known yet are omitted. The error envelope has exactly three keys: `ok`, `error`, and `provenance` (no `status`, `result`, `job`, or `warnings`).

## 2. Common domain types

```ts
type ArchiveFormat = "warc" | "warc.gz" | "wacz";
type Visibility = "private" | "tenant";
type RetentionClass = "ephemeral" | "standard" | "pinned";
type JobState = "queued" | "running" | "cancelling" | "interrupted" | "succeeded" | "failed" | "cancelled";
type ArtifactKind =
  | "validation_report" | "inspect_report" | "cdxj_index"
  | "corpus_jsonl" | "corpus_quality_report" | "dedup_report"
  | "dataset_export" | "dataset_manifest" | "snapshot_body" | "comparison_report";

interface Progress {
  phase: string;        // e.g. "parse", "validate", "index", "extract", "dedup", "export"
  done: number;
  total: number | null;
  unit: string;         // "records" | "bytes" | "documents" | "parts"
  pct: number | null;   // 0–100, one decimal
  message?: string;     // short server-generated status, never archive content
}

interface ArtifactRef {
  artifact_id: string;
  kind: ArtifactKind;
  media_type: string;
  encoding: "identity" | "gzip";
  size_bytes: number;
  sha256: string;       // "sha256:<hex>"
  retention_class: RetentionClass;
  expires_at: string | null;
  partial: boolean;
}

interface SnapshotSelector {
  archive_id: string;
  snapshot_id?: string;
  url?: string;
  timestamp?: string;   // required with url unless "latest" semantics are documented
}
```

## 3. Error taxonomy

| Code | Retryable | Meaning | `details` (bounded) |
| --- | --- | --- | --- |
| `E_INVALID_ARGUMENT` | no | Schema or constraint violation (bad enum, out-of-range, mutually exclusive fields, bad cursor) | `field?`, `reason?` |
| `E_NOT_FOUND` | no | Resource absent or not visible (cross-tenant) | `resource` (`archive`/`job`/`artifact`/`snapshot`), `id` |
| `E_FORBIDDEN` | no | Authenticated but not allowed: missing scope, another agent's private resource, `path` source on HTTP | `required_scope?`, `reason?` |
| `E_UNAUTHENTICATED` | no | Missing, malformed, expired, or revoked bearer token (transport-level) | `reason` |
| `E_PATH_OUTSIDE_ROOT` | no | Local path resolves outside configured roots, symlink escape, NUL, drive letter, UNC | `root_count` |
| `E_PATH_NOT_FOUND` | no | Local path missing or not a regular file | `basename?` |
| `E_UNSUPPORTED_FORMAT` | no | Not `.warc`/`.warc.gz`/`.wacz`, or unsupported codec/format | `detected?` |
| `E_ARCHIVE_CORRUPT` | no | Parse/verify failure: gzip/CRC, WARC framing, WACZ manifest/range, truncated archive | `stage`, `diagnostic_code?`, `offset?` |
| `E_VALIDATION_FAILED` | no | Operation requires a valid archive and validation failed | `error_count`, `warning_count`, `top_codes` |
| `E_LIMIT_EXCEEDED` | no | Input/output exceeds a configured limit or quota | `limit`, `max`, `actual?`, `quota?` |
| `E_BUDGET_EXCEEDED` | no | Job or sync call exceeded wall-clock/CPU/memory/output budget | `budget`, `limit`, `actual?` |
| `E_IDEMPOTENCY_CONFLICT` | no | Same idempotency key with a different request hash | `existing_job_id?`, `existing_request_hash` |
| `E_CONFLICT` | no | State conflict (concurrent mutation, duplicate resource with conflicting attributes) | `state?` |
| `E_JOB_NOT_CANCELLABLE` | no | Job is already `succeeded` or `failed` | `state` |
| `E_JOB_NOT_RESUMABLE` | no | Job state/attempts/checkpoint do not allow resume | `state`, `attempt`, `max_attempts` |
| `E_ARTIFACT_EXPIRED` | no | Artifact passed retention or was deleted | `artifact_id`, `expired_at?` |
| `E_ARTIFACT_CORRUPT` | no | Artifact SHA-256 mismatch on read | `artifact_id`, `expected_sha256`, `actual_sha256` |
| `E_NETWORK_BLOCKED` | no | SSRF/egress policy rejection | `reason` (`scheme`/`private_ip`/`loopback`/`link_local`/`redirect`/`dns`/`port`/`credentials`), `host?` |
| `E_UPSTREAM_TIMEOUT` | yes | URL fetch or remote range request timed out | `host`, `timeout_ms` |
| `E_UPSTREAM_ERROR` | 5xx yes, 4xx no | Remote HTTP error or non-206 range response | `status?`, `host` |
| `E_RATE_LIMITED` | yes | Rate limit or concurrency limit exceeded | `retry_after_ms`, `scope` (`token`/`agent`/`tenant`) |
| `E_ADAPTER_ERROR` | no | CLI adapter failure: missing binary, non-JSON output, unexpected exit, protocol mismatch | `exit_code?`, `stderr_tail?` (sanitized, ≤ 512 chars) |
| `E_NOT_IMPLEMENTED` | no | Capability unavailable in the current adapter/version | `capability`, `adapter` |
| `E_INTERNAL` | yes | Unexpected server error | `request_id` |

Transport mapping:

- Tool execution errors (all codes above except `E_UNAUTHENTICATED` at the HTTP layer) are returned as a successful JSON-RPC response whose `result` has `isError: true` and `structuredContent` equal to the error envelope. This lets the model see and correct the error.
- HTTP transport errors: `400` for malformed JSON bodies with JSON-RPC `-32700`, `401` for missing/invalid/expired/revoked bearer token (with `WWW-Authenticate: Bearer`), `403` for Host/Origin rejection, `404` for unknown paths, `405` for unsupported methods (`GET`/`PUT`, with `Allow: POST, DELETE` and JSON-RPC `-32000`), `406` when `Accept` does not include both `application/json` and `text/event-stream` (JSON-RPC `-32000`), `413` for request bodies over 1 MiB, `415` for unsupported content types, `421` for Host not in the allowlist, `429` for rate limits with `Retry-After` and JSON-RPC `-32000` (`data.code = E_RATE_LIMITED`; token, job-submit agent, and concurrency limits), `500`/`503` for server failures.
- JSON-RPC notifications return HTTP `202` with an empty body; `DELETE /mcp` returns HTTP `200` with an empty body.
- JSON-RPC protocol errors: `-32700` parse error, `-32600` invalid request, `-32601` method not found, `-32602` invalid params for malformed requests or validation outside a recognized tool call, `-32603` internal error. A recognized tool call with invalid arguments, including transport identity fields supplied as arguments or call parameters, returns a successful JSON-RPC result with the standard `E_INVALID_ARGUMENT` error envelope. Transport-level rejections (unsupported method, unacceptable `Accept`, rate limits) use `-32000`.

## 4. Resource budgets and limits

Defaults are configurable by operator flags/env; hard caps MUST NOT be exceeded. Per-call overrides are allowed only where a parameter is listed.

| Limit | Default | Hard cap | Applies to |
| --- | --- | --- | --- |
| `MAX_ARCHIVE_BYTES` | 2 GiB (2,147,483,648) | 2 GiB | `register_archive` path/URL, all archive operations |
| `MAX_RECORDS` | 2,000,000 | 2,000,000 | inspect, validate, index/search, extract |
| `MAX_RECORD_BYTES` | 256 MiB | 256 MiB | MoonBit Core `ReaderLimits`; CLI adapter |
| `MAX_HEADER_BYTES` | 1 MiB | 1 MiB | MoonBit Core `ReaderLimits` |
| `MAX_DECOMPRESSED_BYTES` | 8 GiB cumulative | 8 GiB | per archive across a job |
| `MAX_URL_FETCH_BYTES` | 2 GiB | 2 GiB | `register_archive` URL, remote replay |
| `URL_FETCH_TIMEOUT_MS` | 300,000 | 300,000 | URL fetch |
| `MAX_REDIRECTS` | 5 | 5 | URL fetch, remote replay |
| `MAX_REQUEST_BODY_BYTES` | 1 MiB | 1 MiB | HTTP transport JSON-RPC body |
| `MAX_INLINE_BYTES` | 262,144 (256 KiB) | 262,144 | serialized `structuredContent` of any tool result |
| `MAX_BODY_PREVIEW_BYTES` | 131,072 (128 KiB) | 262,144 | `get_snapshot.max_body_bytes` |
| `MAX_SNAPSHOT_BODY_BYTES` | 64 MiB | 64 MiB | decoded body extraction for `get_snapshot` / `compare_snapshots` |
| `MAX_REPLAY_BYTES` | 64 MiB | 256 MiB | `replayRemote.max_bytes` |
| `MAX_COMPARE_BODY_BYTES` | 8 MiB per side | 8 MiB | `compare_snapshots` |
| `MAX_DIFF_BYTES` | 65,536 | 131,072 | `compare_snapshots.max_diff_bytes` |
| `MAX_DIAGNOSTICS` | 200 | 1,000 | `validate_archive.max_diagnostics` |
| `MAX_SEARCH_LIMIT` | 100 | 500 | `search_snapshots.limit` |
| `MAX_EXTRACT_DOCUMENTS` | 1,000 | 100,000 | `extract_content.max_documents` |
| `MAX_ANALYZE_DOCUMENTS` | 100,000 | 1,000,000 | `analyze_corpus_quality.max_documents` |
| `MAX_DEDUP_DOCUMENTS` | 100,000 | 1,000,000 | `deduplicate_corpus.max_documents` |
| `MAX_EXPORT_DOCUMENTS` | 100,000 | 1,000,000 | `export_dataset.max_documents` |
| `MAX_EXPORT_BYTES` | 512 MiB | 1 GiB | `export_dataset.max_bytes` |
| `MAX_EXPORT_PARTS` | 64 | 64 | `export_dataset.split_bytes` |
| `MAX_ARTIFACT_BYTES` | 1 GiB | 1 GiB | any artifact |
| `MAX_ARTIFACTS_PER_JOB` | 128 | 128 | job artifact list |
| `MAX_PREVIEW_DOCUMENTS` | 10 | 50 | `extract_content.preview_documents` |
| `MAX_PREVIEW_CLUSTERS` | 20 | 100 | `deduplicate_corpus.preview_clusters` |
| `MAX_PREVIEW_EXAMPLES` | 5 | 20 | `analyze_corpus_quality.preview_examples` |
| `MAX_METADATA_KEYS` | 32 | 32 | `register_archive.metadata` (key ≤ 64, value ≤ 512 chars) |
| `MAX_TITLE_CHARS` | 256 | 256 | `register_archive.title` |
| `MAX_JOB_SECONDS` | 900 | 900 | any job wall clock |
| `MAX_JOB_ATTEMPTS` | 3 | 3 | job attempts |
| `JOB_LEASE_SECONDS` | 90 | 90 | worker lease |
| `JOB_HEARTBEAT_SECONDS` | 15 | 15 | worker heartbeat |
| `MAX_CONCURRENT_JOBS_PER_TENANT` | 4 | 4 | job queue |
| `MAX_CONCURRENT_JOBS_PER_AGENT` | 2 | 2 | job queue |
| `WORKERS` | 2 | 8 | worker processes/threads |
| `RATE_LIMIT_RPM` | 120 | 600 | per token (HTTP) |
| `JOB_SUBMIT_RPM` | 20 | 120 | per agent |
| `TENANT_QUOTA_BYTES` | 10 GiB | operator-defined | blobs + artifacts per tenant |
| `AGENT_QUOTA_BYTES` | 4 GiB | operator-defined | blobs + artifacts per agent |
| `RETENTION_EPHEMERAL_HOURS` | 24 | 24 | ephemeral artifacts |
| `RETENTION_STANDARD_DAYS` | 30 | 30 | standard artifacts |
| `RETENTION_JOB_DAYS` | 30 | 30 | terminal job records |
| `RETENTION_AUDIT_DAYS` | 90 | 90 | audit events |
| `IDEMPOTENCY_TTL_HOURS` | 24 | 24 | idempotency keys |

Enforcement rules:

- Limits are enforced **before** allocating large buffers where possible (stat/Content-Length/declared size) and **during** streaming (byte counters, record counters, decompressed byte counters, wall-clock checks).
- Exceeding a limit returns `E_LIMIT_EXCEEDED` (or `E_BUDGET_EXCEEDED` for wall-clock/CPU/output budgets) with `details.limit` and `details.max`.
- A tool result whose serialized `structuredContent` would exceed `MAX_INLINE_BYTES` MUST be truncated at a documented preview boundary with a `truncated: true` flag and, where applicable, an artifact reference. It MUST NOT silently drop data.
- MoonBit Core's own limits (`ReaderLimits`, `RemoteSessionLimits`, WACZ cumulative decompression budget, corpus bounded prefix decompression) remain the first line of defense; Engine limits are additive.

## 5. Idempotency and duplicate-execution control

### 5.1 Idempotency keys

- Applies to: `register_archive`, `validate_archive`, `extract_content`, `analyze_corpus_quality`, `deduplicate_corpus`, `export_dataset`, and internal `JobService.submit`.
- Key format: 16–128 characters, `^[A-Za-z0-9._:-]+$`.
- Scope: `(tenant_id, agent_id, tool_name, idempotency_key)`. Keys from different agents or tools never collide.
- TTL: 24 hours from creation (`IDEMPOTENCY_TTL_HOURS`). Expired keys are treated as absent; the old job remains queryable by `job_id`.
- Storage: SQLite `idempotency_keys` table (see [job-artifact-model.md](job-artifact-model.md) §5).

### 5.2 Canonical request hash

`request_hash = "sha256:" + hex(SHA-256(canonical_json(semantic_args)))`, where `canonical_json`:

1. Removes control fields `idempotency_key`, `async`, `wait_seconds`, `resume`.
2. Sorts object keys lexicographically (UTF-16 code unit order), recursively.
3. Emits compact JSON with no insignificant whitespace, UTF-8 encoded; numbers use ECMAScript `JSON.stringify` formatting (shortest round-trip).
4. Preserves array order and number/string/boolean/null types.

The same canonicalization produces `provenance.inputs_hash`.

### 5.3 Behavior

| State of `(tenant, agent, tool, key)` | Incoming request | Behavior |
| --- | --- | --- |
| Absent or expired | any valid request | Execute/submit; on success store key, `request_hash`, `job_id`/response, `expires_at` |
| Present, same `request_hash` | job `queued`/`running`/`cancelling` | Return the existing job handle (or wait up to `wait_seconds`); no new job |
| Present, same `request_hash` | job `succeeded` | Return the stored result with `provenance.idempotency_replayed = true`; no new job or artifact |
| Present, same `request_hash` | job `interrupted`, `resume` false | Return the existing job handle (`status: accepted`, `job.state: interrupted`); no new job |
| Present, same `request_hash` | job `failed`, `resume` false | Return the stored failure error envelope (`details` include `job_id`, `state`, `attempt`, `max_attempts`); no new job |
| Present, same `request_hash` | job `cancelled`, `resume` false | `E_JOB_NOT_RESUMABLE` with `details` `state`, `attempt`, `max_attempts`, `job_id`; no new job |
| Present, same `request_hash` | job `interrupted`/`failed`/`cancelled`, `resume` true | Resume the existing job if resumable (see [job-artifact-model.md](job-artifact-model.md) §3.4); otherwise `E_JOB_NOT_RESUMABLE` |
| Present, different `request_hash` | any | `E_IDEMPOTENCY_CONFLICT` with `details.existing_job_id` and `details.existing_request_hash` |

Additional rules:

- Sync tools (`register_archive`) store idempotency records only on success. A failed sync call does not consume the key, so the client may retry with the same key.
- `register_archive` also performs **content deduplication** independent of idempotency keys: within `(tenant_id, owner_agent_id)`, registering the same `(sha256, size_bytes)` returns the existing archive with `deduplicated: true` and does not create a new blob or archive row. Cross-agent content dedup is not performed (it would leak existence across agents).
- `cancel_job` is idempotent by `job_id`: cancelling a `cancelled` job returns `ok: true` with `already_terminal: true`; cancelling `succeeded`/`failed` returns `E_JOB_NOT_CANCELLABLE`.
- Read-only tools (`inspect_archive`, `search_snapshots`, `get_snapshot`, `compare_snapshots`, `get_job_status`) are naturally idempotent and do not take an idempotency key.
- Artifact writes are atomic and content-verified; a retried job MUST NOT create duplicate artifacts for the same logical output. On resume, partial artifacts from the previous attempt are marked `partial: true` and deleted before the new attempt commits final artifacts.

## 6. Services

### 6.1 Archive Service

```ts
interface ArchiveService {
  register(input: RegisterArchiveInput, ctx: ServiceContext): Promise<ArchiveRecord>;
  inspect(input: InspectArchiveInput, ctx: ServiceContext): Promise<InspectReport>;
  validate(input: ValidateArchiveInput, ctx: ServiceContext): Promise<JobSubmission<ValidateReport>>;
  get(input: { archive_id: string }, ctx: ServiceContext): Promise<ArchiveRecord>;
  list(input: { cursor?: string; limit?: number; visibility?: "private" | "tenant" | "all" }, ctx: ServiceContext): Promise<Page<ArchiveRecord>>;
  delete(input: { archive_id: string }, ctx: ServiceContext): Promise<{ archive_id: string; deleted_at: string }>;
  openBlob(input: { archive_id: string }, ctx: ServiceContext): Promise<{ path: string; size_bytes: number; sha256: string }>;
}
```

`get`, `list`, `delete`, and `openBlob` are Application API methods used by internal callers and future tools; only `register`, `inspect`, and `validate` are exposed as MCP tools in v0.9.

#### 6.1.1 `register`

```ts
interface RegisterArchiveInput {
  source:
    | { kind: "path"; path: string }   // local stdio only; must resolve inside configured roots
    | { kind: "url"; url: string };    // HTTPS only; SSRF-guarded
  format_hint?: ArchiveFormat;
  title?: string;                      // ≤ 256 chars, control chars stripped
  visibility?: Visibility;             // default "private"
  metadata?: Record<string, string>;   // ≤ 32 keys; key ≤ 64, value ≤ 512 chars
  idempotency_key?: string;
}

interface ArchiveRecord {
  archive_id: string;
  tenant_id: string;
  owner_agent_id: string;
  visibility: Visibility;
  sha256: string;
  size_bytes: number;
  format: ArchiveFormat;
  source: {
    kind: "path" | "url";
    path?: string;          // local only; stored as provided after root validation
    url?: string;           // sanitized: no credentials, no fragment
    final_url?: string;     // after redirects
    fetched_bytes?: number;
    content_type?: string;
  };
  title: string | null;
  metadata: Record<string, string>;
  created_at: string;
  deduplicated: boolean;
}
```

Behavior:

1. Authorize: `write` scope; `source.kind = "path"` on HTTP transport → `E_FORBIDDEN`.
2. Resolve source: for `path`, canonicalize with `realpath`, verify it is a regular file inside a configured root, reject NUL/`..`/drive-letter/UNC escapes; for `url`, run the SSRF guard (§6.3.3) and stream to a temp file with byte cap and timeout.
3. Stream SHA-256 and size; enforce `MAX_ARCHIVE_BYTES`.
4. Detect format from magic bytes (gzip/WARC/WACZ) with `format_hint` as a tie-breaker; reject unknown formats with `E_UNSUPPORTED_FORMAT`, and reject a `format_hint` that contradicts the detected magic bytes with `E_UNSUPPORTED_FORMAT` (`details: { detected, format_hint }`).
5. Check content dedup `(tenant_id, owner_agent_id, sha256, size_bytes)`; if found, return the existing archive with `deduplicated: true`.
6. Atomically move the blob into `tenants/<tenant_id>/blobs/sha256/<aa>/<bb>/<sha256>`, insert `blobs` and `archives` rows in one transaction, write an audit event.
7. Return `ArchiveRecord`. Registration does not parse the archive; `inspect_archive` / `validate_archive` do.

Errors: `E_INVALID_ARGUMENT`, `E_FORBIDDEN`, `E_PATH_OUTSIDE_ROOT`, `E_PATH_NOT_FOUND`, `E_UNSUPPORTED_FORMAT`, `E_LIMIT_EXCEEDED`, `E_NETWORK_BLOCKED`, `E_UPSTREAM_TIMEOUT`, `E_UPSTREAM_ERROR`, `E_IDEMPOTENCY_CONFLICT`, `E_RATE_LIMITED`, `E_INTERNAL`.

Budgets: archive ≤ 2 GiB; URL fetch ≤ 300 s, ≤ 5 redirects, ≤ 2 GiB; metadata ≤ 32 keys; title ≤ 256 chars; idempotency TTL 24 h.

Idempotency: `idempotency_key` + content dedup as in §5.

#### 6.1.2 `inspect`

```ts
interface InspectArchiveInput {
  archive_id: string;
  include_wacz?: boolean; // default true
}

interface InspectReport {
  archive_id: string;
  format: ArchiveFormat;
  size_bytes: number;
  sha256: string;
  records: number;
  types: Record<string, number>; // WARC-Type → count
  offsets: {
    first: number | null;
    last: number | null;
    total_record_bytes: number;
    total_payload_bytes: number;
    min_record_length: number | null;
    max_record_length: number | null;
  };
  wacz: {
    wacz_version: string;
    title: string | null;
    entry_count: number;
    resource_count: number;
    page_count: number;
    cdxj_entry_count: number;
    range_verified_records: number;
    archive_paths: string[];
    index_paths: string[];
    datapackage_digest: string;
    lists_truncated: boolean; // true if any path list exceeded 256 entries
  } | null;
}
```

Behavior: authorize `read` scope and archive visibility; stream the archive through the CLI adapter (`inspect --json`); map the CLI JSON fields (`file` → `archive_id`, `format`, `size_bytes`, `records`, `types`, `offsets`, `wacz`) and add provenance. `offsets` are CLI stream offsets (compressed gzip member offsets for `.warc.gz`), not snapshot logical coordinates. WACZ path lists are capped at 256 entries each with `lists_truncated: true`.

Errors: `E_NOT_FOUND`, `E_FORBIDDEN`, `E_ARCHIVE_CORRUPT`, `E_UNSUPPORTED_FORMAT`, `E_LIMIT_EXCEEDED`, `E_BUDGET_EXCEEDED`, `E_ADAPTER_ERROR`, `E_INTERNAL`.

Budgets: sync budget 120 s; archive ≤ 2 GiB; records ≤ 2,000,000; inline result ≤ 256 KiB.

Idempotency: read-only, naturally idempotent.

#### 6.1.3 `validate`

```ts
interface ValidateArchiveInput extends JobOptions {
  archive_id: string;
  mode?: "strict" | "compat";     // default "strict"
  max_diagnostics?: number;       // 1–1000, default 200
  include_wacz?: boolean;         // default true
  store_report?: boolean;         // default false; if true, write a validation_report artifact
  retention?: RetentionClass;     // default "ephemeral" for validation_report
}

interface ValidateReport {
  archive_id: string;
  format: ArchiveFormat;
  mode: "strict" | "compat";
  valid: boolean;
  record_count: number;
  error_count: number;
  warning_count: number;
  diagnostics: Array<{
    severity: "error" | "warning";
    code: string;
    record_index: number; // -1 for archive-level diagnostics
    offset: number;
    message: string;      // untrusted archive-derived text, bounded ≤ 512 chars
  }>;
  diagnostics_truncated: boolean;
  wacz_verified: boolean | null;
  wacz_version: string | null;
  artifact: ArtifactRef | null;
}
```

Behavior:

1. Authorize `run` scope and archive visibility.
2. Submit a job (`tool_name = "validate_archive"`), or reuse/resume per idempotency.
3. Worker runs `moon-warc validate <path> --strict|--compat --json` via the CLI adapter.
4. Exit code `0` → `valid: true`; exit code `1` with a JSON report → `valid: false` with diagnostics; exit code `1` with a parse error JSON (`{"valid":false,"error":"..."}`) → `valid: false` with a synthetic diagnostic (`code: "PARSE_ERROR"` or `"TRUNCATED_ARCHIVE"`, `record_index: -1`, `offset` from the CLI if present); exit code `2` → `E_ADAPTER_ERROR` (or `E_PATH_NOT_FOUND` when the adapter identifies a missing file).
5. Diagnostics are sorted in CLI order (record order), capped at `max_diagnostics`; `diagnostics_truncated` is true when capped. Counts always reflect the full report.
6. If `store_report` is true, write a `validation_report` artifact (JSON) with provenance; default retention `ephemeral` (24 h).
7. Return `ValidateReport`; if the job is still running after `wait_seconds`, return `status: "accepted"`.

Errors: `E_NOT_FOUND`, `E_FORBIDDEN`, `E_INVALID_ARGUMENT`, `E_LIMIT_EXCEEDED`, `E_BUDGET_EXCEEDED`, `E_IDEMPOTENCY_CONFLICT`, `E_JOB_NOT_RESUMABLE`, `E_RATE_LIMITED`, `E_ADAPTER_ERROR`, `E_INTERNAL`.

Budgets: job wall clock ≤ 900 s; diagnostics ≤ 1,000; report artifact ≤ 64 MiB; inline result ≤ 256 KiB.

Idempotency: job idempotency key; same key + same semantic args returns the same job/result.

### 6.2 Search Service

```ts
interface SearchService {
  searchSnapshots(input: SearchSnapshotsInput, ctx: ServiceContext): Promise<SnapshotPage>;
  ensureIndex(input: { archive_id: string }, ctx: ServiceContext): Promise<IndexStatus>;
  getSnapshotRef(input: { archive_id: string; snapshot_id: string }, ctx: ServiceContext): Promise<SnapshotSummary>;
}

interface SearchSnapshotsInput {
  archive_id: string;
  url?: string;           // exact match after canonicalization
  url_prefix?: string;    // prefix match on URL
  surt_prefix?: string;   // prefix match on SURT key
  text?: string;          // 1–256 chars, case-insensitive substring of URL
  from?: string;          // 4–17 digit WARC timestamp, inclusive
  to?: string;            // 4–17 digit WARC timestamp, inclusive
  mime?: string;          // exact match, or prefix match when ending with "*"
  status?: number;        // 100–599
  record_type?: "response" | "revisit" | "resource" | "request" | "metadata" | "warcinfo";
  sort?: "surt_time" | "time_asc" | "time_desc"; // default "surt_time"
  limit?: number;         // 1–500, default 100
  cursor?: string;
}

interface SnapshotSummary {
  snapshot_id: string;
  url: string;
  surt: string;
  timestamp: string;      // 4–17 digit WARC timestamp, normalized to 17 digits in results
  record_type: string;
  http_status: number | null;
  mime: string | null;
  digest: string | null;
  offset: number;         // logical (decompressed) WARC stream byte offset
  length: number;         // record_length in the logical WARC stream
  record_id: string | null;
}

interface SnapshotPage extends Page<SnapshotSummary> {
  archive_id: string;
  index: { built_at: string; records: number };
}

interface IndexStatus {
  archive_id: string;
  indexed: boolean;
  indexed_at: string | null;
  records: number | null;
  source_sha256: string;
}
```

Behavior:

1. Authorize `read` scope and archive visibility.
2. If the archive has no snapshot index for its current `sha256`, build it: run `moon-warc index <path> --format jsonl --archive-id <arc_...> -o <tmp>` via the CLI adapter (`--archive-id` is required for `--format jsonl`; missing → usage error), parse JSONL lines (each record: `snapshot_id`, logical `offset`/`length`, `url`, `surt`, `timestamp`, `mime`, `status`, `digest`, `record_type`, `record_id` (nullable), `filename`), and insert rows into the `snapshots` table in a single transaction (delete-then-insert for that archive), then update `archives.indexed_at/indexed_sha256/indexed_records`. `filename` is used for WACZ member provenance and is not returned in `SnapshotSummary`/`search_snapshots` results. Index build is idempotent and serialized per archive with a SQLite transaction/lease.
3. Apply filters in SQL over the `snapshots` table; `url` is canonicalized to SURT using the same rules as the core (exact match on `surt` when possible, else exact URL match); `url_prefix`/`surt_prefix` use range scans; `text` uses `instr(lower(url), lower(?)) > 0`; `mime` with trailing `*` uses prefix match; `from`/`to` compare normalized 17-digit timestamps.
4. Sort and paginate with keyset cursors:
   - `surt_time`: `(surt, timestamp, snapshot_id)` ascending.
   - `time_asc` / `time_desc`: `(timestamp, surt, snapshot_id)` ascending/descending.
5. Return `SnapshotPage`; `total_estimate` is the count for the same filters (may be `null` if counting would exceed the sync budget).

Errors: `E_NOT_FOUND`, `E_FORBIDDEN`, `E_INVALID_ARGUMENT`, `E_ARCHIVE_CORRUPT`, `E_LIMIT_EXCEEDED`, `E_BUDGET_EXCEEDED`, `E_ADAPTER_ERROR`, `E_INTERNAL`.

Budgets: sync budget 120 s (including lazy index build); archive ≤ 2 GiB; records ≤ 2,000,000; `limit` ≤ 500; inline result ≤ 256 KiB.

Idempotency: read-only; index build is idempotent and cached.

### 6.3 Replay Service

```ts
interface ReplayService {
  getSnapshot(input: GetSnapshotInput, ctx: ServiceContext): Promise<SnapshotDetail>;
  compareSnapshots(input: CompareSnapshotsInput, ctx: ServiceContext): Promise<ComparisonReport>;
  replayRemote(input: ReplayRemoteInput, ctx: ServiceContext): Promise<ReplayReport>; // internal / v1.0 tool
}
```

#### 6.3.1 `getSnapshot`

```ts
interface GetSnapshotInput {
  archive_id: string;
  snapshot_id?: string;   // either snapshot_id or url is required
  url?: string;
  timestamp?: string;     // with url: 17 digits = exact capture; 4–16 digits = prefix range (earliest capture in that period); omitted → latest capture of url
  include_body?: boolean; // default true
  max_body_bytes?: number; // 1–262144, default 131072
  body_encoding?: "auto" | "utf8" | "base64"; // default "auto"
}

interface SnapshotDetail {
  archive_id: string;
  snapshot_id: string;
  url: string;
  surt: string;
  timestamp: string;      // 4–17 digit WARC timestamp, normalized to 17 digits in results
  record_type: string;
  http_status: number | null;
  mime: string | null;
  record_id: string | null;
  offset: number;         // logical (decompressed) WARC stream byte offset
  length: number;         // record_length in the logical WARC stream
  digest: string | null; // WARC-Payload-Digest if present
  headers: Record<string, string>; // selected response headers, ≤ 64 entries, control chars stripped
  body: {
    encoding: "utf8" | "base64";
    data: string;
    bytes: number;        // bytes returned in data
    total_bytes: number;  // full decoded body size
    sha256: string;       // SHA-256 of full decoded body
    truncated: boolean;
    decoded: boolean;     // false if Content-Encoding was unsupported (br/zstd) and raw entity returned
    content_encoding: string | null;
  } | null;
}
```

Behavior:

1. Authorize `read` scope and archive visibility.
2. Resolve the snapshot: if `snapshot_id` is given, verify it matches the deterministic ID for the record at `(logical offset, length)` (look up in `snapshots` index; build the index lazily if needed); if `url` is given, find the capture at the requested timestamp (a 17-digit timestamp matches exactly; a shorter 4–16 digit timestamp is expanded to the prefix range `[ts + "0"..., ts + "9"...]` and returns the earliest matching capture in that period) or the latest capture for that URL. Ambiguous or missing → `E_NOT_FOUND` (with `details.resource = "snapshot"`).
3. Extract the record via the CLI adapter (`snapshot` subcommand, v0.9): parse the WARC/WACZ record at the indexed logical offset/length (decompressed WARC stream coordinates), decode HTTP chunked transfer encoding and `Content-Encoding` (`identity`, `gzip`, `deflate`), and return metadata + full decoded body hash. Unsupported encodings (`br`, `zstd`) return the raw entity with `decoded: false` and `content_encoding` set.
4. If `include_body` is true, return at most `max_body_bytes` of the body in the requested encoding (`auto`: UTF-8 for textual MIME when valid UTF-8, otherwise base64). The server may return fewer bytes than `max_body_bytes` to keep the serialized result within `MAX_INLINE_BYTES` (especially for base64). `truncated` is true whenever `bytes < total_bytes`; `sha256` and `total_bytes` always describe the full decoded body (up to `MAX_SNAPSHOT_BODY_BYTES`).
5. If the full decoded body exceeds `MAX_SNAPSHOT_BODY_BYTES` (64 MiB), return `E_LIMIT_EXCEEDED` with `details.limit = "MAX_SNAPSHOT_BODY_BYTES"`.

Errors: `E_NOT_FOUND`, `E_FORBIDDEN`, `E_INVALID_ARGUMENT`, `E_ARCHIVE_CORRUPT`, `E_LIMIT_EXCEEDED`, `E_BUDGET_EXCEEDED`, `E_ADAPTER_ERROR`, `E_NOT_IMPLEMENTED`, `E_INTERNAL`.

Budgets: sync budget 60 s; body preview ≤ 256 KiB; full body ≤ 64 MiB; headers ≤ 64 entries.

Idempotency: read-only.

#### 6.3.2 `compareSnapshots`

```ts
interface CompareSnapshotsInput {
  left: SnapshotSelector;
  right: SnapshotSelector;
  mode?: "auto" | "text" | "metadata"; // default "auto"
  max_diff_bytes?: number;             // 0–131072, default 65536
  context_lines?: number;              // 0–10, default 3
  ignore_whitespace?: boolean;         // default false
}

interface ComparisonReport {
  left: SnapshotDetailSummary;
  right: SnapshotDetailSummary;
  metadata_diff: {
    changed: Array<{ field: string; left: unknown; right: unknown }>;
    unchanged: string[];
  };
  body: {
    equal: boolean;
    mode: "text" | "metadata";
    diff_mode: "myers" | "linear" | null; // null in metadata mode; "linear" when the bounded Myers diff falls back
    similarity: number | null; // token Jaccard in [0,1] for text; null for metadata/binary
    lines_added: number;
    lines_removed: number;
    diff: string | null;       // unified diff preview, truncated to max_diff_bytes
    diff_truncated: boolean;
    left_sha256: string;
    right_sha256: string;
  };
  summary: string; // server-generated, e.g. "http_status changed 200 → 404; 12 lines added, 3 removed; similarity 0.87"
}

interface SnapshotDetailSummary {
  archive_id: string;
  snapshot_id: string;
  url: string;
  timestamp: string;      // 4–17 digit WARC timestamp, normalized to 17 digits in results
  http_status: number | null;
  mime: string | null;
  body_bytes: number;
  body_sha256: string;
}
```

Behavior:

1. Authorize `read` scope and visibility for both archives (they may differ).
2. Resolve both snapshots with the same rules as `getSnapshot`; extract full decoded bodies (each ≤ `MAX_COMPARE_BODY_BYTES` = 8 MiB, else `E_LIMIT_EXCEEDED`).
3. Compare metadata fields: `url`, `timestamp`, `http_status`, `mime`, `content_encoding`, selected headers (`content-type`, `content-language`, `etag`, `last-modified`, `location`), `body_bytes`, `body_sha256`.
4. Choose mode: `auto` → `text` if both MIME types are textual (`text/*`, `application/json`, `application/xml`, `application/javascript`, `application/xhtml+xml`) and both bodies are valid UTF-8; otherwise `metadata`. Explicit `text` on non-text/binary returns `E_INVALID_ARGUMENT`.
5. In `text` mode, normalize line endings, optionally ignore whitespace, compute a unified diff with `context_lines` (bounded Myers diff, labeled `diff_mode: "myers"`; when the edit distance exceeds the bound, a linear prefix/suffix diff labeled `diff_mode: "linear"`), count added/removed lines, compute token Jaccard similarity over whitespace-separated tokens (case-sensitive, after optional whitespace normalization), and truncate the diff preview to `max_diff_bytes` with `diff_truncated: true`.
6. `body.equal` is true iff `left_sha256 == right_sha256` (byte equality) — similarity is reported separately.
7. Return `ComparisonReport`. This method is synchronous only; it does not create a job or artifact.

Errors: `E_NOT_FOUND`, `E_FORBIDDEN`, `E_INVALID_ARGUMENT`, `E_ARCHIVE_CORRUPT`, `E_LIMIT_EXCEEDED`, `E_BUDGET_EXCEEDED`, `E_ADAPTER_ERROR`, `E_NOT_IMPLEMENTED`, `E_INTERNAL`.

Budgets: sync budget 60 s; each body ≤ 8 MiB; diff preview ≤ 128 KiB; inline result ≤ 256 KiB.

Idempotency: read-only.

#### 6.3.3 `replayRemote` (internal; v1.0 tool candidate)

```ts
interface ReplayRemoteInput {
  wacz_url: string;       // HTTPS only, SSRF-guarded
  target_url?: string;    // default: first page in pages.jsonl
  timestamp?: string;     // default: latest capture of target_url
  tail_bytes?: number;    // 1024–1048576, default 65664
  max_bytes?: number;     // default 64 MiB, max 256 MiB
}

interface ReplayReport {
  wacz: string;
  wacz_version: string;
  title: string | null;
  url: string;
  timestamp: string;
  surt: string;
  archive_path: string;
  offset: number;
  length: number;
  record_id: string | null;
  http_status: number | null;
  mime: string | null;
  body_bytes: number;
  body_sha256: string;
  stats: {
    total_archive_bytes: number;
    fetched_bytes: number;
    request_count: number;
    round_trips: number;
    bandwidth_saved_pct: number;
  };
  requests: Array<{ tag: string; start: number; end_inclusive: number; length: number; purpose: string }>;
}
```

Behavior: wraps the existing CLI `replay` subcommand (Sans-IO `WaczRemoteSession` + HTTP 206 Range requests with `Accept-Encoding: identity`), with the SSRF guard applied to `wacz_url` and every redirect. Not exposed as one of the 12 MCP tools in v0.9; the CLI adapter and future `replay_remote` tool use it. Errors include `E_NETWORK_BLOCKED`, `E_UPSTREAM_TIMEOUT`, `E_UPSTREAM_ERROR`, `E_ARCHIVE_CORRUPT`, `E_LIMIT_EXCEEDED`.

### 6.4 Corpus Service

```ts
interface CorpusService {
  extractContent(input: ExtractContentInput, ctx: ServiceContext): Promise<JobSubmission<ExtractContentResult>>;
  analyzeQuality(input: AnalyzeQualityInput, ctx: ServiceContext): Promise<JobSubmission<QualityReport>>;
  deduplicate(input: DeduplicateInput, ctx: ServiceContext): Promise<JobSubmission<DedupResult>>;
  exportDataset(input: ExportDatasetInput, ctx: ServiceContext): Promise<JobSubmission<DatasetExportResult>>;
}
```

#### 6.4.1 `extractContent`

```ts
interface CorpusFilter {
  url_prefix?: string;
  from?: string;
  to?: string;
  mime?: string;          // default "text/html"; supports trailing "*" prefix
  status_min?: number;    // default 200
  status_max?: number;    // default 299
}

interface ExtractContentInput extends JobOptions {
  archive_id: string;
  filter?: CorpusFilter;
  min_chars?: number;          // 0–100000, default 80
  max_chars?: number;          // 1000–2000000, default 500000
  allowed_languages?: string[]; // e.g. ["en","zh"]; omitted = all detected languages
  dedup?: "none" | "exact" | "simhash" | "minhash" | "hybrid"; // default "none"
  max_documents?: number;      // 1–100000, default 1000
  max_body_bytes?: number;     // 1–16777216, default 2097152 (HTML scan cap)
  preview_documents?: number;  // 0–50, default 10
  artifact_format?: "jsonl" | "jsonl.gz"; // default "jsonl"
  retention?: RetentionClass;  // default "standard"
  require_valid?: boolean;     // default false; if true, strict-validate first and fail with E_VALIDATION_FAILED
}

interface ExtractContentResult {
  archive_id: string;
  summary: {
    records_scanned: number;
    html_candidates: number;
    documents_extracted: number;
    documents_dropped: number;
    dropped: {
      non_html: number;
      http_status: number;
      too_short: number;
      low_quality: number;
      language: number;
      exact_dup: number;
      near_dup: number;
      unsupported_encoding: number;
    };
    total_input_bytes: number;
    total_output_chars: number;
    languages: Record<string, number>;
  };
  documents_preview: Array<{
    record_id: string;
    url: string;
    surt: string;
    date: string;
    title: string | null;
    language: string;
    text: string;            // preview only, ≤ 2000 chars per document
    char_count: number;
    word_count: number;
    alpha_ratio: number;
    duplicate_line_ratio: number;
    unique_token_ratio: number;
    quality_score: number;
    content_sha256: string;
    simhash: string;
    warc_offset: number;
    warc_length: number;
  }>;
  preview_truncated: boolean;
  artifact: ArtifactRef; // kind "corpus_jsonl"
}
```

Behavior:

1. Authorize `run` scope and archive visibility.
2. If `require_valid` is true, run strict validation first; if invalid, fail the job with `E_VALIDATION_FAILED` and `details.top_codes`.
3. Submit a job (`tool_name = "extract_content"`). The worker runs the CLI adapter `extract` command with the requested config (`--dedup`, `--min-chars`, `--max-chars`, `--max-docs`, filter flags, `--max-body-bytes`, `--artifact-format`), writing the corpus JSONL/JSONL.GZ to the job temp directory. `extract` defaults to `--dedup none` to match the tool default; `clean` (v0.8.8) keeps its hybrid default for human/CI use.
4. The adapter returns corpus stats (`records`, `kept_documents`, `dropped.*`, `jsonl_bytes`) plus per-document metadata; the Engine streams the corpus artifact to compute language counts and preview documents (first `preview_documents`, text truncated to 2000 chars each).
5. Commit the corpus artifact (`kind: "corpus_jsonl"`, `media_type: "application/x-ndjson"`, encoding `identity` or `gzip`, retention as requested), verify SHA-256, and return `ExtractContentResult`.
6. `documents_preview` is capped by `preview_documents` and by `MAX_INLINE_BYTES`; `preview_truncated` is true if either cap applied. The artifact always contains all extracted documents (up to `max_documents`).

Errors: `E_NOT_FOUND`, `E_FORBIDDEN`, `E_INVALID_ARGUMENT`, `E_ARCHIVE_CORRUPT`, `E_ARTIFACT_CORRUPT`, `E_VALIDATION_FAILED`, `E_LIMIT_EXCEEDED`, `E_BUDGET_EXCEEDED`, `E_IDEMPOTENCY_CONFLICT`, `E_JOB_NOT_RESUMABLE`, `E_RATE_LIMITED`, `E_ADAPTER_ERROR`, `E_NOT_IMPLEMENTED`, `E_INTERNAL`.

Budgets: job wall clock ≤ 900 s; documents ≤ 100,000; HTML scan ≤ 16 MiB/doc; artifact ≤ 1 GiB; inline result ≤ 256 KiB.

Idempotency: job idempotency key.

#### 6.4.2 `analyzeQuality`

```ts
interface AnalyzeQualityInput extends JobOptions {
  archive_id?: string;          // exactly one of archive_id / corpus_artifact_id
  corpus_artifact_id?: string;
  filter?: CorpusFilter;        // only with archive_id
  min_chars?: number;           // only with archive_id, default 80
  max_chars?: number;           // only with archive_id, default 500000
  max_documents?: number;       // 1–1000000, default 100000
  preview_examples?: number;    // 0–20, default 5
  store_report?: boolean;       // default true
  retention?: RetentionClass;   // default "standard"
}

interface QualityReport {
  source: { kind: "archive" | "artifact"; archive_id?: string; corpus_artifact_id?: string };
  documents: number;
  total_chars: number;
  total_words: number;
  avg_chars: number;
  median_chars: number;
  quality_score: { mean: number; p50: number; p90: number };
  languages: Record<string, number>;
  domains: Array<{ domain: string; documents: number }>; // top 10
  quality_histogram: Array<{ bucket: string; count: number }>; // 0.0–0.2, ..., 0.8–1.0
  duplicates: { exact_sha256: number; simhash_near: number; minhash_near: number };
  extraction: {
    records_scanned: number;
    html_candidates: number;
    kept: number;
    dropped: ExtractContentResult["summary"]["dropped"];
  } | null;
  warnings: string[];
  examples: Array<{ url: string; title: string | null; language: string; quality_score: number; char_count: number }>;
  artifact: ArtifactRef | null; // kind "corpus_quality_report"
}
```

Behavior:

1. Authorize `run` scope; validate exactly one source and its visibility.
2. If `archive_id` is given, run the CLI adapter `extract` command with the requested filter/min/max chars into a temporary corpus artifact (not exposed), then analyze. If `corpus_artifact_id` is given, verify the artifact exists, is not expired, is `kind: "corpus_jsonl"`, and verify its SHA-256 before reading.
3. Submit a job (`tool_name = "analyze_corpus_quality"`). The worker runs the CLI adapter `quality` command over the corpus JSONL (or the extraction + quality pipeline for an archive source).
4. Aggregate metrics from `CorpusDocument` fields: `char_count`, `word_count`, `quality_score`, `language`, `content_sha256`, `simhash`, `url` domain. `duplicates.exact_sha256` counts duplicate `content_sha256` values; `simhash_near` counts documents within Hamming distance 3 of an earlier document; `minhash_near` counts documents with MinHash similarity ≥ 0.8 to an earlier document (using the core's default thresholds; reported as diagnostics, not a dedup decision).
5. If `store_report` is true, write a `corpus_quality_report` JSON artifact with provenance; default retention `standard`.
6. Return `QualityReport`; examples are capped by `preview_examples` and inline size.

Errors: `E_NOT_FOUND`, `E_FORBIDDEN`, `E_INVALID_ARGUMENT`, `E_ARCHIVE_CORRUPT`, `E_ARTIFACT_EXPIRED`, `E_ARTIFACT_CORRUPT`, `E_LIMIT_EXCEEDED`, `E_BUDGET_EXCEEDED`, `E_IDEMPOTENCY_CONFLICT`, `E_JOB_NOT_RESUMABLE`, `E_RATE_LIMITED`, `E_ADAPTER_ERROR`, `E_NOT_IMPLEMENTED`, `E_INTERNAL`.

Budgets: job wall clock ≤ 900 s; documents ≤ 1,000,000; report artifact ≤ 64 MiB; inline result ≤ 256 KiB.

Idempotency: job idempotency key.

#### 6.4.3 `deduplicate`

```ts
interface DeduplicateInput extends JobOptions {
  corpus_artifact_id: string;
  method?: "exact" | "simhash" | "minhash" | "hybrid"; // default "hybrid"
  simhash_max_hamming?: number;  // 0–16, default 3
  minhash_threshold?: number;    // 0.5–1.0, default 0.8
  keep?: "first" | "longest" | "highest_quality"; // default "first"
  preview_clusters?: number;     // 0–100, default 20
  max_documents?: number;        // 1–1000000, default 100000
  retention?: RetentionClass;    // default "standard"
}

interface DedupResult {
  input_artifact_id: string;
  method: "exact" | "simhash" | "minhash" | "hybrid";
  documents_in: number;
  documents_kept: number;
  documents_dropped: number;
  dropped: { exact: number; simhash: number; minhash: number };
  clusters: Array<{
    cluster_id: string;
    kept_document: { record_id: string; url: string; content_sha256: string };
    duplicates: Array<{
      record_id: string;
      url: string;
      content_sha256: string;
      reason: "exact" | "simhash" | "minhash";
      distance?: number;    // Hamming distance for simhash
      similarity?: number;  // MinHash similarity for minhash
    }>;
    size: number;
  }>;
  clusters_truncated: boolean;
  artifacts: {
    deduplicated_corpus: ArtifactRef; // kind "corpus_jsonl"
    dedup_report: ArtifactRef;        // kind "dedup_report"
  };
}
```

Behavior:

1. Authorize `run` scope; verify the input artifact exists, is not expired, is `kind: "corpus_jsonl"`, and matches its SHA-256.
2. Submit a job (`tool_name = "deduplicate_corpus"`). The worker runs the CLI adapter `dedup` command with the requested method/thresholds/keep policy over the corpus JSONL.
3. Dedup semantics follow MoonBit Core: `exact` compares normalized `content_sha256`; `simhash` uses 64-bit Charikar SimHash with 4-band LSH and Hamming distance ≤ `simhash_max_hamming`; `minhash` uses 64-permutation MinHash LSH with threshold `minhash_threshold`; `hybrid` applies exact, then simhash, then minhash. `keep` selects the survivor within a cluster (`first` = earliest input order, `longest` = highest `char_count`, `highest_quality` = highest `quality_score`; ties break by earliest input order).
4. Write two artifacts: `deduplicated_corpus` (`corpus_jsonl`, kept documents only, original order) and `dedup_report` (JSON schema `moon-warc.dedup/1` with all clusters, counts, thresholds, provenance; see [job-artifact-model.md](job-artifact-model.md) §4.2.1). `clusters` in the result is a preview capped by `preview_clusters` and inline size; `clusters_truncated` is true if capped.
5. Return `DedupResult`.

Errors: `E_NOT_FOUND`, `E_FORBIDDEN`, `E_INVALID_ARGUMENT`, `E_ARTIFACT_EXPIRED`, `E_ARTIFACT_CORRUPT`, `E_LIMIT_EXCEEDED`, `E_BUDGET_EXCEEDED`, `E_IDEMPOTENCY_CONFLICT`, `E_JOB_NOT_RESUMABLE`, `E_RATE_LIMITED`, `E_ADAPTER_ERROR`, `E_NOT_IMPLEMENTED`, `E_INTERNAL`.

Budgets: job wall clock ≤ 900 s; documents ≤ 1,000,000; artifacts ≤ 1 GiB each; inline result ≤ 256 KiB.

Idempotency: job idempotency key.

#### 6.4.4 `exportDataset`

```ts
interface ExportDatasetInput extends JobOptions {
  corpus_artifact_id: string;
  format?: "jsonl" | "jsonl.gz"; // default "jsonl.gz"
  fields?: string[];             // subset of standard corpus fields; default all
  include_provenance?: boolean;  // default true; adds "_provenance" to each record
  max_documents?: number;        // 1–1000000, default 100000
  max_bytes?: number;            // 1–1073741824, default 536870912
  split_bytes?: number | null;   // optional; 1 MiB–max_bytes; max 64 parts
  name?: string;                 // default "dataset"; ≤ 64 chars, [A-Za-z0-9._-]
  retention?: RetentionClass;    // default "standard"
}

interface DatasetExportResult {
  dataset: {
    name: string;
    format: "jsonl" | "jsonl.gz";
    documents: number;
    bytes: number;
    parts: Array<{
      part: number;
      artifact_id: string;
      filename: string; // e.g. "part-00001.jsonl.gz"
      documents: number;
      size_bytes: number;
      sha256: string;
    }>;
    manifest_artifact_id: string;
    manifest: {
      schema: "moon-warc.dataset/1";
      created_at: string;
      name: string;
      format: "jsonl" | "jsonl.gz";
      documents: number;
      bytes: number;
      parts: Array<{ part: number; filename: string; documents: number; size_bytes: number; sha256: string }>;
      source: { corpus_artifact_id: string; archive_id: string | null; archive_sha256: string | null };
      fields: string[];
      include_provenance: boolean;
      provenance: Provenance;
      license_note: string;
    };
  };
}
```

Behavior:

1. Authorize `run` scope; verify the input artifact exists, is not expired, is `kind: "corpus_jsonl"`, and matches its SHA-256.
2. Validate `fields` against the standard corpus fields: `record_id`, `url`, `surt`, `date`, `title`, `language`, `text`, `char_count`, `word_count`, `alpha_ratio`, `duplicate_line_ratio`, `unique_token_ratio`, `quality_score`, `content_sha256`, `simhash`, `warc_offset`, `warc_length`. Unknown fields → `E_INVALID_ARGUMENT`.
3. Submit a job (`tool_name = "export_dataset"`). The worker runs the CLI adapter `export` command: filter fields, optionally add `_provenance` (`{ archive_id, archive_sha256, corpus_artifact_id, record_id, url, date, warc_offset, warc_length, exported_at, tool_version }`), encode `jsonl` or `jsonl.gz`, split into parts if `split_bytes` is set (each part ≤ `split_bytes`, ≤ 64 parts), and write a `dataset_manifest` JSON artifact.
4. Enforce `max_documents`, `max_bytes`, `MAX_EXPORT_PARTS`, and `MAX_ARTIFACT_BYTES`; if exceeded, fail the job with `E_LIMIT_EXCEEDED` and do not commit partial artifacts.
5. Commit each part as a `dataset_export` artifact and the manifest as a `dataset_manifest` artifact, all with provenance and the requested retention class. Return `DatasetExportResult`.

Errors: `E_NOT_FOUND`, `E_FORBIDDEN`, `E_INVALID_ARGUMENT`, `E_ARTIFACT_EXPIRED`, `E_ARTIFACT_CORRUPT`, `E_LIMIT_EXCEEDED`, `E_BUDGET_EXCEEDED`, `E_IDEMPOTENCY_CONFLICT`, `E_JOB_NOT_RESUMABLE`, `E_RATE_LIMITED`, `E_ADAPTER_ERROR`, `E_NOT_IMPLEMENTED`, `E_INTERNAL`.

Budgets: job wall clock ≤ 900 s; documents ≤ 1,000,000; total bytes ≤ 1 GiB; parts ≤ 64; inline result ≤ 256 KiB.

Idempotency: job idempotency key.

### 6.5 Job Service

```ts
interface JobService {
  submit<T>(input: JobSubmitInput<T>, ctx: ServiceContext): Promise<JobRecord>;
  get(input: { job_id: string; include_result?: boolean; include_artifacts?: boolean }, ctx: ServiceContext): Promise<JobStatus>;
  wait(input: { job_id: string; wait_seconds: number }, ctx: ServiceContext): Promise<JobStatus>;
  cancel(input: { job_id: string; reason?: string; grace_seconds?: number }, ctx: ServiceContext): Promise<CancelJobResult>;
  resume(input: { job_id: string }, ctx: ServiceContext): Promise<JobStatus>;
  list(input: { state?: JobState; cursor?: string; limit?: number }, ctx: ServiceContext): Promise<Page<JobSummary>>;
  reap(input: { now: string }, ctx: ServiceContext): Promise<{ interrupted: number; expired_artifacts: number }>;
}

interface JobSubmitInput<T> {
  tool_name: string;
  archive_id?: string;
  request: T;
  request_hash: string;
  idempotency_key?: string;
  max_attempts?: number; // default 3
  priority?: number;     // default 0
}

interface CancelJobResult extends JobStatus {
  already_terminal: boolean; // true when the job was already cancelled
  poll_after_ms?: number;    // present when state is "cancelling"
}

interface JobStatus {
  job_id: string;
  tool: string;
  state: JobState;
  attempt: number;
  max_attempts: number;
  progress: Progress;
  created_at: string;
  started_at: string | null;
  updated_at: string;
  finished_at: string | null;
  cancel_requested: boolean;
  resumable: boolean;
  result: unknown | null;       // domain result when succeeded and include_result
  artifacts: ArtifactRef[];     // when include_artifacts
  artifacts_truncated: boolean;
  error: { code: ErrorCode; message: string; retryable: boolean; details?: Record<string, unknown> } | null;
  provenance: Provenance;
}
```

Behavior:

- `submit`: authorize `run` scope; enforce per-agent/per-tenant concurrency and job submit rate limits; apply idempotency (§5); insert a `jobs` row in `queued` state and an `idempotency_keys` row in one transaction; wake a worker.
- `get`: authorize `read` scope; load job; if the job belongs to another agent in the same tenant and is private → `E_FORBIDDEN`; cross-tenant → `E_NOT_FOUND`. `include_result` defaults true; `include_artifacts` defaults true. Artifacts are listed up to `MAX_ARTIFACTS_PER_JOB` (128); `artifacts_truncated` is set if more exist.
- `wait`: long-poll up to `wait_seconds` (0–60) for a terminal state; returns the latest `JobStatus`.
- `cancel`: authorize `cancel` scope; ownership check (owner agent or `admin`); if `queued` → transition directly to `cancelled`; if `running` → set `cancel_requested_at`, state `cancelling`, signal the worker/child process, wait up to `grace_seconds` (0–30, default 5) for `cancelled`; if still cancelling, return `state: "cancelling"` with `poll_after_ms`. If `succeeded`/`failed` → `E_JOB_NOT_CANCELLABLE`. If already `cancelled` → return `CancelJobResult` with `already_terminal: true` (idempotent).
- `resume`: internal method used by tool-level `resume: true`; transitions `interrupted`, retryable `failed`, or explicitly resumed `cancelled` jobs to `queued` with `attempt + 1` if `attempt < max_attempts` and a valid checkpoint exists; otherwise `E_JOB_NOT_RESUMABLE`.
- `reap`: called on startup and periodically; marks `running` jobs with expired leases as `interrupted`; deletes expired artifacts and orphan temp files; returns counts.

Errors: `E_NOT_FOUND`, `E_FORBIDDEN`, `E_INVALID_ARGUMENT`, `E_JOB_NOT_CANCELLABLE`, `E_JOB_NOT_RESUMABLE`, `E_IDEMPOTENCY_CONFLICT`, `E_RATE_LIMITED`, `E_LIMIT_EXCEEDED`, `E_INTERNAL`.

Budgets: max attempts 3; lease 90 s; heartbeat 15 s; wall clock 900 s; concurrency 4/tenant, 2/agent; workers 2 (max 8); job records retained 30 days.

Idempotency: `submit` handles idempotency keys; `cancel` is idempotent by `job_id`.

### 6.6 Artifact Service

```ts
interface ArtifactService {
  put(input: ArtifactPutInput, ctx: ServiceContext): Promise<ArtifactRecord>;
  stat(input: { artifact_id: string }, ctx: ServiceContext): Promise<ArtifactRecord>;
  open(input: { artifact_id: string; max_bytes?: number }, ctx: ServiceContext): Promise<ArtifactStream>;
  readText(input: { artifact_id: string; max_bytes?: number }, ctx: ServiceContext): Promise<{ text: string; truncated: boolean; artifact: ArtifactRecord }>;
  list(input: { job_id?: string; archive_id?: string; kind?: ArtifactKind; cursor?: string; limit?: number }, ctx: ServiceContext): Promise<Page<ArtifactRecord>>;
  delete(input: { artifact_id: string }, ctx: ServiceContext): Promise<{ artifact_id: string; deleted_at: string }>;
  verify(input: { artifact_id: string }, ctx: ServiceContext): Promise<{ artifact_id: string; ok: boolean; expected_sha256: string; actual_sha256: string }>;
  gc(input: { now: string; dry_run?: boolean }, ctx: ServiceContext): Promise<GcReport>;
}

interface ArtifactPutInput {
  tenant_id: string;
  agent_id: string;
  job_id?: string;
  archive_id?: string;
  kind: ArtifactKind;
  media_type: string;
  encoding: "identity" | "gzip";
  filename: string;          // sanitized [A-Za-z0-9._-]{1,128}; server-generated
  source_path: string;       // temp file under the job temp dir; never client-supplied
  retention_class: RetentionClass;
  visibility: Visibility;
  provenance: Provenance;
  partial?: boolean;
}

interface ArtifactRecord extends ArtifactRef {
  tenant_id: string;
  agent_id: string;
  job_id: string | null;
  archive_id: string | null;
  filename: string;
  storage_key: string;       // tenants/<tenant_id>/artifacts/<artifact_id>/<filename>
  visibility: Visibility;
  created_at: string;
  deleted_at: string | null;
  provenance: Provenance;
}
```

Behavior:

- `put`: internal only; services call it with a server-generated temp file. It verifies size ≤ `MAX_ARTIFACT_BYTES`, computes SHA-256 while streaming, checks tenant/agent quota, writes atomically to `tenants/<tenant_id>/artifacts/<artifact_id>/<filename>` (temp file in the same directory + fsync + rename), writes `provenance.json`, inserts the `artifacts` row in a transaction, and updates usage counters. It never accepts a client path or filename.
- `stat`/`open`/`readText`: authorize `read` scope; check visibility/ownership; check `expires_at`/`deleted_at` → `E_ARTIFACT_EXPIRED`; verify SHA-256 before returning data (streaming verification for `open`; full verification for `readText` up to `max_bytes` default 1 MiB, max 16 MiB) → `E_ARTIFACT_CORRUPT` on mismatch.
- `list`: filter by `job_id`/`archive_id`/`kind` within tenant/agent visibility; cursor pagination, `limit` 1–100 default 50.
- `delete`: soft delete (`deleted_at`), remove file asynchronously or immediately; owner agent or `admin`.
- `verify`: recompute SHA-256 and compare with the stored value.
- `gc`: delete expired artifacts (`expires_at <= now`), orphan temp files older than 24 h, and blobs with `refcount = 0` and no archive references; `dry_run` reports without deleting.

Errors: `E_NOT_FOUND`, `E_FORBIDDEN`, `E_ARTIFACT_EXPIRED`, `E_ARTIFACT_CORRUPT`, `E_LIMIT_EXCEEDED`, `E_INVALID_ARGUMENT`, `E_INTERNAL`.

Budgets: artifact ≤ 1 GiB; tenant quota 10 GiB; agent quota 4 GiB; `readText` ≤ 16 MiB; retention classes as in [job-artifact-model.md](job-artifact-model.md) §4.

Idempotency: artifacts are immutable and server-identified; `put` is not client-idempotent. Job resume replaces partial artifacts rather than duplicating final ones.

## 7. Transport mapping

| MCP tool | Service method | Required scope | Sync / job |
| --- | --- | --- | --- |
| `register_archive` | `ArchiveService.register` | `write` | sync |
| `inspect_archive` | `ArchiveService.inspect` | `read` | sync |
| `validate_archive` | `ArchiveService.validate` | `run` | job-capable |
| `search_snapshots` | `SearchService.searchSnapshots` | `read` | sync |
| `get_snapshot` | `ReplayService.getSnapshot` | `read` | sync |
| `compare_snapshots` | `ReplayService.compareSnapshots` | `read` | sync |
| `extract_content` | `CorpusService.extractContent` | `run` | job-capable |
| `analyze_corpus_quality` | `CorpusService.analyzeQuality` | `run` | job-capable |
| `deduplicate_corpus` | `CorpusService.deduplicate` | `run` | job-capable |
| `export_dataset` | `CorpusService.exportDataset` | `run` | job-capable |
| `get_job_status` | `JobService.get` / `wait` | `read` | sync |
| `cancel_job` | `JobService.cancel` | `cancel` | sync |

Local stdio and remote HTTP use the same table. The only transport-specific rule is that `register_archive` with `source.kind = "path"` is rejected on HTTP with `E_FORBIDDEN`.

## 8. CLI execution adapter contract

The Engine MUST access MoonBit Core only through `ExecutionAdapter`. The phase-1 `CliExecutionAdapter` spawns `moon-warc` with an argv array (`shell: false`), `--json` output, and maps exit codes. The adapter is the only place that knows CLI argv and JSON shapes.

### 8.1 Command mapping

| Adapter method | CLI command | Availability | Notes |
| --- | --- | --- | --- |
| `version()` | `moon-warc --version` | v0.8.8 | Returns `moon-warc <version>`; verified at startup |
| `inspect()` | `moon-warc inspect <path> --json` | v0.8.8 | Single-file JSON: `file`, `format`, `size_bytes`, `records`, `types`, `offsets`, `wacz?` |
| `validate()` | `moon-warc validate <path> --strict\|--compat --json` | v0.8.8 | Exit `0` valid, `1` invalid/data error, `2` usage/I/O; JSON report or `{valid:false,error}` |
| `index()` | `moon-warc index <path> --format cdxj\|jsonl [--archive-id <arc_...>] -o <out>` | v0.8.8 (`cdxj`) + v0.9 (`jsonl`) | `--archive-id <arc_...>` is required for `--format jsonl` (missing → usage error); `cdxj` for human/CI; `jsonl` for `search_snapshots`: one JSON object per record with `snapshot_id`, logical `offset`/`length`, `url`, `surt`, `timestamp`, `mime`, `status`, `digest`, `record_type`, `record_id` (nullable), `filename`; `filename` is used for WACZ member provenance and is not returned in `search_snapshots` results; Engine parses into SQLite `snapshots` |
| `extract()` | `moon-warc extract <path> -o <out.jsonl> --json` | v0.9 addition | Wraps `CorpusPipeline`/`build_corpus` with the `extract_content` config: `--dedup none\|exact\|simhash\|minhash\|hybrid` (default `none`), `--min-chars`, `--max-chars`, `--max-docs`, `--url-prefix`, `--from`, `--to`, `--mime`, `--status-min`, `--status-max`, `--allowed-languages`, `--max-body-bytes`, `--artifact-format jsonl\|jsonl.gz`; JSON stats match `clean --json` (`records`, `kept_documents`, `dropped.*`, `jsonl_bytes`) |
| `snapshot()` | `moon-warc snapshot <path> --snapshot-id <id> --archive-id <arc_...> \| --url <url> [--timestamp <ts>] \| --offset <n> [--length <n>] [--max-body-bytes <n>] [--body-encoding auto\|utf8\|base64] [--no-body] --json` | v0.9 addition | `--snapshot-id` requires `--archive-id`; `--length` requires `--offset`; selectors are mutually exclusive. `offset`/`length` use the same logical WARC stream semantics as `index --format jsonl`; the CLI scans the WARC on the fly (no persisted index). Returns snapshot metadata, decoded body (UTF-8 or base64) with `body.sha256`, `decoded`, `content_encoding`; `--no-body` omits the body |
| `dedup()` | `moon-warc dedup <corpus.jsonl> --method <m> --simhash-max-hamming <n> --minhash-threshold <t> --keep <k> --preview-clusters <n> --max-documents <n> -o <out.jsonl> --report <report.json> --json` | v0.9 addition | Uses MoonBit Core SimHash/MinHash LSH; writes kept corpus + full report |
| `quality()` | `moon-warc quality <corpus.jsonl> --json --preview-examples <n> --max-documents <n> [-o <report.json>]` | v0.9 addition | Aggregates `CorpusDocument` metrics; optional `-o <report.json>` |
| `export()` | `moon-warc export <corpus.jsonl> --format jsonl\|jsonl.gz --corpus-artifact-id <id> [--fields <csv>] [--include-provenance\|--no-provenance] [--split-bytes <n>] [--name <name>] [--max-documents <n>] [--max-bytes <n>] [--archive-id <id>] [--archive-sha256 <sha>] -o <out> --manifest <manifest.json> --json` | v0.9 addition | Writes dataset part(s) + manifest; `--corpus-artifact-id` is required and recorded in the manifest source/provenance |
| `replay()` | `moon-warc replay <wacz-url> [--url <u>] [--timestamp <t>] [--tail-bytes <n>] --json` | v0.8.8 CLI; adapter method planned for v1.0 | Not part of the v0.9 `ExecutionAdapter` interface; `ReplayService.replayRemote` (internal, no MCP tool) returns `E_NOT_IMPLEMENTED` with `{capability:"replay_remote",adapter:"cli"}` |

`clean` (v0.8.8) remains the human/CI command and keeps its default hybrid dedup; the adapter uses `extract`, whose default `--dedup none` matches the `extract_content` tool default. `compare_snapshots` is Engine orchestration: it calls `snapshot()` twice and computes metadata/text diff in TypeScript. `search_snapshots` is Engine orchestration: it calls `index --format jsonl --archive-id <arc_...>` and parses the JSONL records into SQLite. Neither reimplements WARC parsing.

### 8.2 Invocation rules

- **Binary resolution:** `MOON_WARC_BIN` if set, else `moon-warc` on `PATH`; verify `--version` at startup and record `moon_warc_version` in provenance. Missing binary → `E_ADAPTER_ERROR` (or `E_NOT_IMPLEMENTED` for v0.9-only subcommands not present in an older CLI).
- **No shell:** `spawn(binary, argv, { shell: false, cwd: jobTempDir, env: minimalEnv, stdio: ["ignore", "pipe", "pipe"] })`. Never interpolate user input into a command string. Always pass `--` before positional paths so paths beginning with `-` are not parsed as options.
- **Minimal environment:** `PATH`, `HOME`, `TMPDIR`, `LANG=C.UTF-8`, and explicit `MOON_WARC_*` variables. Never pass bearer tokens, API keys, or unrelated host environment variables to the child.
- **Output handling:** large outputs go to files under the job temp directory (`-o`/`--report`/`--manifest`), not stdout. Stdout is capped at 16 MiB and stderr at 1 MiB; exceeding caps kills the child and returns `E_LIMIT_EXCEEDED`/`E_ADAPTER_ERROR`. JSON is parsed strictly; non-JSON stdout is `E_ADAPTER_ERROR` with a sanitized stderr tail.
- **Exit code mapping:** `0` → success; `1` → domain result if valid JSON report is present (e.g. `valid: false`), else `E_ARCHIVE_CORRUPT`; `2` → `E_NOT_IMPLEMENTED` when stderr reports an unknown subcommand, `E_PATH_NOT_FOUND` if stderr indicates a missing file, `E_FORBIDDEN` if stderr indicates a permission denial, else `E_ADAPTER_ERROR`; signal/timeout → `E_BUDGET_EXCEEDED` or `E_JOB_NOT_CANCELLABLE` context.
- **Timeout and cancellation:** per-job wall-clock timer sends `SIGTERM` to the child process group, waits 5 s, then `SIGKILL`. Cancellation follows the same path. Temp files are removed on failure/cancel; checkpointed temp files are retained for resume.
- **File safety:** temp directories are `0700`, files `0600`, created under `$MOON_WARC_HOME/tenants/<tenant_id>/tmp/<job_id>/` for job-scoped work (including synchronous `validate_archive`); synchronous operations without a job (`register_archive`, lazy snapshot index build) use `tmp/<request_id>/`; paths are server-generated; no client-supplied output path ever reaches the CLI.
- **Contract tests:** `mcp/tests/` exercises the adapter and tools against the native CLI binary built in CI (`moon build cmd/moon-warc --target native --release`), including argument/JSON-shape assertions; there is no separate CLI JSON fixture directory and no JS-target CLI contract test in CI.

### 8.3 Native adapter (v1.0)

`NativeExecutionAdapter` implements the same interface in-process using MoonBit compiled to JS/Wasm (or an N-API binding), returning the same JSON shapes. It is selected with `MOON_WARC_ADAPTER=native`; default remains `cli` in v0.9. Services and tools MUST NOT branch on adapter kind except for `provenance.adapter`.

## 9. Concurrency and consistency guarantees

- **Archives are immutable.** Once registered, the blob at `blobs/sha256/...` is never modified; `archive_id` maps to one `sha256` and `size_bytes`.
- **Snapshot indexes are derived and idempotent.** `snapshots` rows for an archive are replaced atomically when the index is (re)built; concurrent builds for the same archive are serialized by a transaction/lease.
- **Artifacts are immutable.** A committed artifact's bytes never change; reads verify SHA-256. Partial artifacts are never returned by `get_job_status` as final results.
- **Jobs have a single runner.** A job is claimed by one worker via a transactional lease; heartbeats extend the lease; expired leases become `interrupted` and are resumable.
- **SQLite transactions** wrap multi-row mutations (archive + blob, job + idempotency key, artifact + usage). WAL mode gives readers a consistent snapshot; `busy_timeout = 5000` handles local multi-process contention.
- **Read-your-writes** holds within the same process/connection; cross-process readers see committed transactions after WAL checkpoint/commit visibility.
- **Cancellation is cooperative and bounded.** A cancelled job stops at the next record/phase boundary or after the child-process grace period; no final artifact is committed after cancellation.
- **Idempotency TTL** is 24 h; expired keys do not delete jobs or artifacts.

## 10. Related documents

- [Tool schemas](tools.md) — wire-level JSON Schemas, annotations, examples, per-tool limits.
- [Job/Artifact model](job-artifact-model.md) — state machine, SQLite DDL, storage layout, retention, GC.
- [Threat model](threat-model.md) — controls behind the security-related error codes.
- [Acceptance metrics](acceptance-metrics.md) — how these contracts are verified for v0.9.
- [ARCHITECTURE.md](../ARCHITECTURE.md) — MoonBit Core architecture and CLI behavior.
- [LIMITATIONS.md](../LIMITATIONS.md) — core format and scope boundaries.
