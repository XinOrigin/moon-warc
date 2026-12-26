# Job and Artifact Data Model (`moon-warc.jobs/1`)

Status: **Architecture Freeze — Week 1**  
Scope: durable jobs, cancellation, resume, idempotency keys, immutable artifacts, storage layout, retention, and the SQLite metadata schema for v0.9.  
Related: [README](README.md) · [ADR-001](adr-001-mcp-first.md) · [Application API](application-api.md) · [Tool schemas](tools.md) · [Threat model](threat-model.md) · [Acceptance metrics](acceptance-metrics.md)

## 1. Design principles

1. **Durable before fast.** A tool call that can outlive a host timeout is a job persisted in SQLite before any work starts. A server restart never loses a job.
2. **Single runner per job.** A job is claimed by one worker through a transactional lease; heartbeats extend the lease; expired leases become `interrupted` and are resumable.
3. **Idempotent by construction.** Clients can retry with the same `idempotency_key`; content-addressed archives and atomic artifact writes prevent duplicates.
4. **Immutable artifacts.** Once committed, artifact bytes never change. Reads verify SHA-256. Partial artifacts are never presented as final.
5. **Everything is owned.** Every job, artifact, archive, and audit event is scoped to `(tenant_id, agent_id)` with explicit visibility.
6. **Bounded resources.** Every job has a wall-clock budget, attempt limit, output cap, and concurrency slot; every artifact has a size cap, quota check, and retention class.
7. **Traceable provenance.** Every artifact carries the provenance of the tool, versions, inputs hash, archive/snapshot/job IDs, and timestamp.

## 2. Identifiers

| Entity | Format | Generation | Example |
| --- | --- | --- | --- |
| `archive_id` | `arc_<ULID>` | Server-generated on registration | `arc_01JFB2Q9X7K3M4N5P6Q7R8S9T0` |
| `job_id` | `job_<ULID>` | Server-generated on submit | `job_01JFB2Q9X7K3M4N5P6Q7R8S9T0` |
| `artifact_id` | `art_<ULID>` | Server-generated on commit | `art_01JFB2Q9X7K3M4N5P6Q7R8S9T0` |
| `request_id` | `req_<ULID>` | Server-generated per tool call | `req_01JFB2Q9X7K3M4N5P6Q7R8S9T0` |
| `snapshot_id` | `snap_<26-char Crockford Base32>` | Deterministic from `archive_id`, logical `offset`, `length` | `snap_01JFB2Q9X7K3M4N5P6Q7R8S9T0` |
| `cluster_id` | `clu_<26-char Crockford Base32>` | Deterministic from kept `record_id` | `clu_01JFB2Q9X7K3M4N5P6Q7R8S9T0` |
| `tenant_id` | `^[a-z0-9][a-z0-9_-]{1,63}$` | Configured / token claim | `local`, `acme` |
| `agent_id` | `^[a-z0-9][a-z0-9_-]{1,63}$` | Configured / token claim | `local`, `agent-1` |

ULID rules:

- 128 bits: 48-bit millisecond timestamp + 80-bit cryptographically random payload, encoded as 26 uppercase Crockford Base32 characters (`0-9A-HJKMNP-TV-Z`, excluding `I`, `L`, `O`, `U`).
- IDs are case-sensitive; regexes use uppercase only.
- ULIDs are generated with `crypto.randomBytes` (or `crypto.randomUUID`-derived entropy); monotonicity within a millisecond is not required, but IDs MUST be unique.
- `snapshot_id` derivation: `base32_crockford(SHA-256(utf8(archive_id + "\0" + decimal(logical_offset) + "\0" + decimal(length)))[0..16])`, 26 chars, no padding. Encoding treats the 16 bytes as a big-endian 128-bit value and emits the most-significant 5-bit groups first; the final group is padded with 2 zero bits on the right. The same record always yields the same `snapshot_id`; different records in the same archive cannot collide in practice (128-bit truncation).
- `cluster_id` derivation: `base32_crockford(SHA-256(utf8(kept_record_id))[0..16])`, 26 chars, same encoding.

**Logical WARC stream coordinates.** In snapshot IDs, `snapshots` rows, `SnapshotSummary`, and `SnapshotDetail`, `offset` is the byte offset of the record's first byte in the **logical (decompressed) WARC stream**, and `length` is the record's `record_length` (header + payload + trailing CRLF) in that stream. For plain `.warc`, the logical offset equals the file offset; for `.warc.gz` and `.wacz`, it is the offset in the decompressed WARC stream (not the compressed gzip member offset). `snapshot_id` is derived from `(archive_id, logical offset, length)`.

**Multi-member WACZ.** For a `.wacz` container with multiple `archive/` resources, the logical WARC stream is the virtual concatenation of the decompressed WARC streams of all `archive/` resources in the order they appear in `datapackage.json` `resources` (the order reported by `WaczInspection.archive_paths`), with no separator or padding between members. Records are ordered member by member; a record's logical `offset` is the sum of the `record_length` values of all preceding records across all members plus its offset within its own member's decompressed stream, and `length` is its `record_length` within that member. `snapshot_id` derivation uses this cross-member logical offset. `index --format jsonl` records carry the member basename in `filename` (e.g. `part-00001.warc.gz`), and `get_snapshot`/`compare_snapshots` resolve records by the same cross-member coordinates.

## 3. Job model

### 3.1 Job record

```ts
interface JobRecord {
  job_id: string;
  tenant_id: string;
  agent_id: string;
  tool_name: "validate_archive" | "extract_content" | "analyze_corpus_quality" | "deduplicate_corpus" | "export_dataset";
  archive_id: string | null;
  state: JobState;
  attempt: number;              // 0 before first claim; increments on each claim/resume
  max_attempts: number;         // default 3
  priority: number;             // default 0; higher runs first
  progress: Progress;
  request_json: string;         // canonical semantic request (no control fields)
  request_hash: string;         // "sha256:<hex>"
  idempotency_key: string | null;
  checkpoint_json: string | null;
  result_json: string | null;
  error_json: string | null;
  cancel_requested_at: string | null;
  cancel_reason: string | null;
  lease_owner: string | null;   // worker id
  lease_expires_at: string | null;
  heartbeat_at: string | null;
  created_at: string;
  started_at: string | null;
  updated_at: string;
  finished_at: string | null;
}
```

Public `JobStatus` (see [tools.md](tools.md) §13) is a projection of `JobRecord` plus artifact refs and provenance; it never exposes `lease_owner`, `request_json`, or internal paths.

### 3.2 State machine

```mermaid
stateDiagram-v2
  [*] --> queued: submit
  queued --> running: claim (lease)
  queued --> cancelled: cancel before claim
  queued --> failed: preflight error (non-retryable)
  running --> succeeded: commit artifacts + result
  running --> failed: error (retryable or not)
  running --> cancelling: cancel requested
  running --> interrupted: lease expired / server restart
  cancelling --> cancelled: worker acknowledges or grace timeout
  cancelling --> failed: cleanup error (non-retryable)
  interrupted --> queued: resume (attempt + 1)
  failed --> queued: resume if retryable and attempt < max_attempts
  cancelled --> queued: resume if explicitly requested and attempt < max_attempts
  succeeded --> [*]
  failed --> [*]
  cancelled --> [*]
```

States:

| State | Terminal | Meaning |
| --- | --- | --- |
| `queued` | no | Persisted, waiting for a worker slot |
| `running` | no | Claimed by a worker with a valid lease; child process/phase in progress |
| `cancelling` | no | Cancellation requested; waiting for the worker to stop or grace timeout |
| `interrupted` | no | Lease expired (crash/restart) or worker lost; resumable from checkpoint |
| `succeeded` | yes | Result and artifacts committed |
| `failed` | yes | Terminal failure; `error_json` populated; may be resumable if `retryable` and attempts remain |
| `cancelled` | yes | Cancelled by owner/admin; partial artifacts discarded; checkpoint retained for explicit resume |

Transition rules:

- `queued → running` only via the transactional claim query (§5.4); `attempt` increments by 1; `started_at` is set on first claim; `lease_owner`/`lease_expires_at`/`heartbeat_at` are set.
- `running → succeeded` only after all artifacts are committed and `result_json` is written in the same transaction as the state change.
- `running → failed` writes `error_json` and `finished_at`; `retryable` is derived from the error code (see [application-api.md](application-api.md) §3).
- `running → cancelling` sets `cancel_requested_at` and `cancel_reason`; the worker checks cancellation at record/phase boundaries and the adapter terminates the child process group.
- `cancelling → cancelled` sets `finished_at`, deletes partial artifacts and temp files, and keeps `checkpoint_json` for resume.
- `running → interrupted` happens when the reaper finds `lease_expires_at < now`; the worker's lease is no longer valid and any late writes MUST be rejected by a lease check (`WHERE job_id = ? AND lease_owner = ? AND state = 'running'`).
- `interrupted → queued` (resume) increments `attempt` on the next claim, not on the transition; `resume_requested_at` may be recorded in `checkpoint_json` metadata.
- `failed → queued` only if `error.retryable` is true and `attempt < max_attempts`; `cancelled → queued` only via explicit `resume: true` and `attempt < max_attempts`.
- `succeeded` is immutable; no transition out.

### 3.3 Lifecycle

1. **Submit.** Tool handler validates input, computes `request_hash`, checks scope/visibility, and calls `JobService.submit`. In one SQLite transaction: check/insert `idempotency_keys` (if key present), insert `jobs` row (`state = 'queued'`, `attempt = 0`), insert `job_attempts` row only when claimed (not at submit), insert an audit event. Wake a worker (in-process condition variable or polling every 250 ms).
2. **Claim.** A worker runs the claim query (§5.4) in `BEGIN IMMEDIATE`: selects the highest-priority oldest `queued` job within concurrency limits, sets `state = 'running'`, `attempt = attempt + 1`, `lease_owner = worker_id`, `lease_expires_at = now + 90s`, `heartbeat_at = now`, `started_at = coalesce(started_at, now)`, `updated_at = now`, and inserts a `job_attempts` row. If the job has a checkpoint, the worker resumes from it.
3. **Heartbeat.** Every 15 s the worker updates `heartbeat_at` and `lease_expires_at = now + 90s` with a lease-checked `UPDATE`. If the update affects 0 rows, the worker has lost the lease and MUST stop (kill child, discard uncommitted output).
4. **Progress.** The worker updates `progress_json` at phase boundaries and at most once per second (to bound SQLite writes): `{ phase, done, total, unit, pct, message? }`. `message` is server-generated and never contains archive content.
5. **Checkpoint.** Every 1,000 records or 5 seconds (whichever comes first), the worker writes `checkpoint_json` in a lease-checked transaction. Checkpoints are small (≤ 16 KiB) and contain only offsets/counters/temp file names, never archive content.
6. **Complete.** The worker commits artifacts (atomic file writes + SHA-256 + SQLite rows) and then updates the job to `succeeded` with `result_json` and `finished_at` in one transaction. If the job was cancelled while committing, the lease/state check fails and the worker deletes the just-written artifacts (or marks them `partial` and lets GC remove them).
7. **Fail.** The worker writes `error_json` (`{ code, message, retryable, details }`) and `finished_at`, state `failed`. Retryable failures may be resumed by the client with `resume: true` and the same idempotency key.
8. **Cancel.** See §3.4.
9. **Reap.** On startup and every 30 s, the reaper marks expired leases as `interrupted`, deletes expired artifacts, and removes orphan temp files/directories older than 24 h.

### 3.4 Cancellation

- **Queued job:** `cancel` transitions `queued → cancelled` directly in one transaction, sets `cancel_requested_at`, `cancel_reason`, `finished_at`; no worker is involved; `already_terminal: false`.
- **Running job:** `cancel` sets `cancel_requested_at`, `cancel_reason`, and `state = 'cancelling'` in a lease-independent transaction (the owner may cancel even if the worker is busy). The worker checks `cancel_requested_at` at every record/phase boundary (at least every 250 ms during long CLI calls via a watcher) and sends `SIGTERM` to the CLI child process group, waits 5 s, then `SIGKILL`. The worker then transitions `cancelling → cancelled`, deletes partial artifacts and temp files, keeps `checkpoint_json`, and sets `finished_at`.
- **Grace timeout:** `cancel_job` waits up to `grace_seconds` (0–30, default 5) for a terminal state. If the job is still `cancelling`, it returns `state: "cancelling"` with `poll_after_ms: 500`; the client polls `get_job_status`.
- **Already terminal:** if the job is `cancelled`, `cancel` returns `ok: true` with `already_terminal: true` (idempotent). If `succeeded` or `failed`, it returns `E_JOB_NOT_CANCELLABLE` with `details.state`.
- **Partial artifacts:** artifacts committed before cancellation are not part of the final result; any artifact with `partial = 1` is deleted by the worker or GC and never returned as a final artifact. Checkpoints may reference temp files under the job temp directory; those files are retained for resume until the job is purged.
- **Authorization:** only the owning agent (`job.agent_id == ctx.agent_id`) or an `admin` scope may cancel. Cross-tenant → `E_NOT_FOUND`; same-tenant other agent → `E_FORBIDDEN`.

### 3.5 Resume

Resume is exposed at the tool level as `resume: true` together with the original `idempotency_key` on the job-capable tool. The server looks up the idempotency key, verifies the request hash matches, and calls `JobService.resume(job_id)`.

Resume preconditions:

1. The job exists and is visible to the caller.
2. `attempt < max_attempts` (default 3).
3. The job state is one of:
   - `interrupted` — always resumable if a checkpoint exists or the job can restart from phase 0.
   - `failed` — resumable only if `error.retryable` is true.
   - `cancelled` — resumable only with explicit `resume: true`.
4. The checkpoint is valid (`schema == "moon-warc.checkpoint/1"`, `request_hash` matches, referenced temp files exist or the phase can restart).

Resume behavior:

- Transition to `queued` (keeping the same `job_id`), set `resume_requested_at` in the checkpoint metadata, clear `error_json`/`finished_at`/`cancel_requested_at`/`cancel_reason`, and wake a worker.
- The next claim increments `attempt` and records a new `job_attempts` row.
- The worker resumes from the checkpoint phase/offset when the adapter supports it; otherwise it restarts the current phase from the beginning, reusing already-committed intermediate artifacts where safe. Final artifacts are committed only on success; partial artifacts from the previous attempt are deleted first.
- If the job is already `queued`/`running`/`cancelling`, `resume: true` is a no-op that returns the current job handle (no duplicate execution).
- If the job is `succeeded`, `resume: true` returns the stored result with `idempotency_replayed: true` (no new execution).
- If preconditions fail → `E_JOB_NOT_RESUMABLE` with `details: { state, attempt, max_attempts }`.

Checkpoint schema:

```json
{
  "schema": "moon-warc.checkpoint/1",
  "request_hash": "sha256:...",
  "phase": "extract",
  "records_processed": 1200,
  "byte_offset": 456789,
  "documents_written": 56,
  "temp_files": ["corpus.partial.jsonl"],
  "adapter_state": { "cli_resume_supported": false },
  "updated_at": "2026-12-24T15:30:05.000Z"
}
```

Resume granularity in v0.9:

- **Phase-level resume** is always supported: a job restarts the interrupted phase from its beginning, preserving completed phases (e.g., a completed extraction phase is not re-run when export fails).
- **Record-level resume** is supported where the CLI adapter exposes an offset/resume flag (v0.9 CLI additions may add `--resume-from-offset` for `extract`/`dedup`/`export`); otherwise the phase restarts. The checkpoint records `adapter_state.cli_resume_supported` so behavior is explicit and testable.
- Resume never changes the job's semantic request; a different request requires a new idempotency key and a new job.

### 3.6 Idempotency keys

Table `idempotency_keys`:

| Column | Type | Notes |
| --- | --- | --- |
| `tenant_id` | TEXT | part of PK |
| `agent_id` | TEXT | part of PK |
| `tool_name` | TEXT | part of PK |
| `idempotency_key` | TEXT | part of PK; 16–128 chars |
| `request_hash` | TEXT | `sha256:<hex>` of canonical semantic args |
| `job_id` | TEXT | nullable for sync tools |
| `response_json` | TEXT | stored response for sync tools / completed jobs |
| `created_at` | TEXT | ISO 8601 UTC |
| `expires_at` | TEXT | `created_at + 24h` |

Rules:

- Lookup and insert happen inside the same `BEGIN IMMEDIATE` transaction as job creation, so concurrent retries cannot create two jobs.
- Same key + same hash: return existing job/response; never create a second job or artifact.
- Same key + different hash: `E_IDEMPOTENCY_CONFLICT` with `existing_job_id` and `existing_request_hash`.
- Expired keys are ignored (treated as absent) and deleted by the reaper; the old job remains queryable by `job_id`.
- Keys are scoped per agent and tool; two agents using the same key string do not collide.
- `register_archive` stores the key only on success; failed sync calls do not consume the key.
- `cancel_job` does not use idempotency keys; it is idempotent by `job_id`.

### 3.7 Concurrency, fairness, and quotas

- **Workers:** default 2 worker loops per server process (`WORKERS`, max 8). Each worker claims at most one job at a time.
- **Per-agent cap:** at most 2 jobs in `running` state per `agent_id` (`MAX_CONCURRENT_JOBS_PER_AGENT`).
- **Per-tenant cap:** at most 4 jobs in `running` state per `tenant_id` (`MAX_CONCURRENT_JOBS_PER_TENANT`).
- **Queue order:** `priority DESC, created_at ASC, job_id ASC`. Priority is server-assigned (default 0); clients cannot set it in v0.9.
- **Rate limits:** `JOB_SUBMIT_RPM` (default 20/min per agent) and `RATE_LIMIT_RPM` (default 120/min per token on HTTP). Exceeding returns `E_RATE_LIMITED` with `retry_after_ms`.
- **Wall clock:** each job attempt has a 900 s budget (`MAX_JOB_SECONDS`); exceeding it fails the job with `E_BUDGET_EXCEEDED` (retryable false; client may retry with smaller scope and a new key).
- **Output budget:** artifacts are capped at 1 GiB each and by `MAX_EXPORT_BYTES`/`MAX_EXPORT_PARTS` for exports; exceeding fails with `E_LIMIT_EXCEEDED`.
- **Quotas:** tenant 10 GiB, agent 4 GiB (blobs + artifacts); checked before committing artifacts and before storing a new archive blob. Exceeding returns `E_LIMIT_EXCEEDED` with `details.quota`.

### 3.8 Job retention

- Terminal jobs (`succeeded`, `failed`, `cancelled`) are retained for 30 days (`RETENTION_JOB_DAYS`), then purged by the reaper together with their `job_attempts` rows and `idempotency_keys` rows (if still present).
- Non-terminal jobs (`queued`, `running`, `cancelling`, `interrupted`) are never purged by age; `interrupted` jobs older than 30 days with no resume are marked `failed` with `E_BUDGET_EXCEEDED` and then purged on the normal schedule.
- Purging a job does not delete artifacts that are still within their own retention; artifacts reference `job_id` with `ON DELETE SET NULL`.
- Audit events for job submit/cancel/resume/complete are retained 90 days (`RETENTION_AUDIT_DAYS`).

## 4. Artifact model

### 4.1 Artifact record

```ts
interface ArtifactRecord {
  artifact_id: string;          // art_<ULID>
  tenant_id: string;
  agent_id: string;
  job_id: string | null;
  archive_id: string | null;
  kind: ArtifactKind;
  media_type: string;
  encoding: "identity" | "gzip";
  filename: string;             // sanitized [A-Za-z0-9._-]{1,128}
  storage_key: string;          // tenants/<tenant_id>/artifacts/<artifact_id>/<filename>
  size_bytes: number;
  sha256: string;               // "sha256:<hex>"
  retention_class: "ephemeral" | "standard" | "pinned";
  visibility: "private" | "tenant";
  partial: boolean;
  provenance: Provenance;
  created_at: string;
  expires_at: string | null;    // null for pinned
  deleted_at: string | null;
}
```

### 4.2 Artifact kinds

| Kind | Media type | Encoding | Producer | Default retention |
| --- | --- | --- | --- | --- |
| `validation_report` | `application/json` | `identity` | `validate_archive` (`store_report: true`) | `ephemeral` (24 h) |
| `inspect_report` | `application/json` | `identity` | reserved (future) | `ephemeral` |
| `cdxj_index` | `text/x-cdxj` | `identity` | reserved (search index cache) | `standard` |
| `corpus_jsonl` | `application/x-ndjson` | `identity` or `gzip` | `extract_content`, `deduplicate_corpus` | `standard` (30 d) |
| `corpus_quality_report` | `application/json` | `identity` | `analyze_corpus_quality` | `standard` |
| `dedup_report` | `application/json` | `identity` | `deduplicate_corpus` | `standard` (schema `moon-warc.dedup/1`, §4.2.1) |
| `dataset_export` | `application/x-ndjson` or `application/gzip` | `identity` or `gzip` | `export_dataset` | `standard` |
| `dataset_manifest` | `application/json` | `identity` | `export_dataset` | `standard` |
| `snapshot_body` | `application/octet-stream` or `text/*` | `identity` | reserved (future full-body export) | `ephemeral` |
| `comparison_report` | `application/json` | `identity` | reserved (future stored compare) | `ephemeral` |

Rules:

- `kind` determines the default retention; the tool's `retention` parameter may override it to `ephemeral`, `standard`, or `pinned` (subject to quota).
- `media_type` is set by the producer; `encoding` is `gzip` only when the file bytes are gzip-compressed (e.g., `jsonl.gz`), otherwise `identity`.
- `filename` is server-generated and sanitized: `[A-Za-z0-9._-]{1,128}`, no path separators, no leading dot, no `..`. Examples: `corpus.jsonl`, `corpus.jsonl.gz`, `report.json`, `part-00001.jsonl.gz`, `manifest.json`.
- `partial` is `1` only for artifacts written by an in-progress attempt; partial artifacts are never returned by `get_job_status` as final artifacts and are deleted on cancel/resume/failure.

#### 4.2.1 `dedup_report` schema (`moon-warc.dedup/1`)

This is the JSON emitted by `moon-warc dedup ... --report <report.json>` (and by `--json` on stdout, with `clusters` capped by `--preview-clusters`):

```json
{
  "schema": "moon-warc.dedup/1",
  "input": "/tmp/job/corpus.jsonl",
  "output": "/tmp/job/kept.jsonl",
  "report": "/tmp/job/report.json",
  "method": "hybrid",
  "simhash_max_hamming": 3,
  "minhash_threshold": 0.8,
  "keep": "first",
  "documents_in": 2,
  "documents_kept": 1,
  "documents_dropped": 1,
  "dropped": { "exact": 0, "simhash": 1, "minhash": 0 },
  "clusters": [
    {
      "cluster_id": "clu_01JFB2Q9X7K3M4N5P6Q7R8S9T0",
      "kept_document": { "record_id": "<urn:uuid:...0001>", "url": "https://example.org/", "content_sha256": "4a1b..." },
      "duplicates": [
        { "record_id": "<urn:uuid:...0002>", "url": "https://mirror.example.org/", "content_sha256": "4a1c...", "reason": "simhash", "distance": 2 }
      ],
      "size": 2
    }
  ],
  "clusters_truncated": false,
  "mapping": [
    { "index": 0, "record_id": "<urn:uuid:...0001>", "url": "https://example.org/", "content_sha256": "4a1b...", "kept": true, "reason": "kept", "cluster_id": "clu_01JFB2Q9X7K3M4N5P6Q7R8S9T0" },
    { "index": 1, "record_id": "<urn:uuid:...0002>", "url": "https://mirror.example.org/", "content_sha256": "4a1c...", "kept": false, "reason": "simhash", "cluster_id": "clu_01JFB2Q9X7K3M4N5P6Q7R8S9T0", "kept_record_id": "<urn:uuid:...0001>", "distance": 2 }
  ]
}
```

- `input`, `output`, and `report` are the paths passed to the CLI (`<corpus.jsonl>`, `-o <out.jsonl>`, `--report <report.json>`).
- `clusters` in the `--report` file contains every cluster (`clusters_truncated: false`); `--json` stdout uses the same shape with `clusters` capped by `--preview-clusters` and `clusters_truncated: true` when capped.
- Each cluster has `cluster_id`, `kept_document` (`record_id`, `url`, `content_sha256`), `duplicates` (`record_id`, `url`, `content_sha256`, `reason`, plus `distance` for `simhash` or `similarity` for `minhash`), and `size` (member count including the kept document). `kept_document`/`duplicates` match the `DedupResult` cluster shape in [tools.md](tools.md) §11.
- `mapping` has one entry per input document in input order: `index`, `record_id`, `url`, `content_sha256`, `kept`, `reason` (`kept` or the duplicate reason), `cluster_id`, plus `kept_record_id` and `distance`/`similarity` for dropped documents.
- `content_sha256` is lowercase hex without the `sha256:` prefix (the CLI normalizes it).
- The CLI's internal `DedupCluster`/`DedupDuplicate` structs use indices (`kept_index`, `members`, `doc_index`), but the serialized report expands them to the `kept_document`/`duplicates`/`mapping` objects above.
- Engine extensions: the Engine MAY add optional `input_artifact_id`, `output_artifact_id` (the `deduplicated_corpus` artifact), and `provenance` (`moon-warc.provenance/1` of the producing job) fields to the stored `dedup_report` artifact; these are additive optional extensions and are not emitted by the CLI.

### 4.3 Immutability and atomic writes

1. The worker writes to a temp file in the job temp directory (`tenants/<tenant_id>/tmp/<job_id>/<name>.tmp`) with mode `0600`.
2. It streams bytes through a SHA-256 hasher and a byte counter; exceeding `MAX_ARTIFACT_BYTES` or quota aborts and deletes the temp file.
3. It fsyncs the temp file, then moves it into `tenants/<tenant_id>/artifacts/<artifact_id>/<filename>` (same filesystem; atomic `rename`), fsyncs the directory.
4. It writes `provenance.json` in the same artifact directory (atomic write).
5. In one SQLite transaction, it inserts the `artifacts` row and updates tenant/agent usage counters. If the transaction fails, the files are removed (or left for orphan GC).
6. On read, the Artifact Service verifies the stored SHA-256 against the file bytes; mismatch → `E_ARTIFACT_CORRUPT`. `open` streams verification; `readText` verifies the full file up to its `max_bytes` cap.

### 4.4 Storage layout

```text
$MOON_WARC_HOME/                              # default ~/.moon-warc; mode 0700
  config.json                                 # optional operator config (roots, network policy, quotas)
  metadata.sqlite3                            # SQLite metadata (WAL; -wal/-shm alongside)
  logs/                                       # structured JSONL logs, rotated; no secrets
  tenants/
    <tenant_id>/
      blobs/
        sha256/
          <aa>/<bb>/<sha256>                  # immutable archive bytes, mode 0600; aa/bb = first 4 hex chars
      artifacts/
        <artifact_id>/
          <filename>                          # immutable artifact file, mode 0600
          provenance.json                     # provenance sidecar, mode 0600
      tmp/
        <job_id>/                             # per-job scratch, mode 0700; cleaned on finish/cancel/startup
```

Rules:

- `MOON_WARC_HOME` defaults to `~/.moon-warc`; it MUST be a directory owned by the server user with mode `0700`. Subdirectories are created with `0700`, files with `0600`.
- Blob paths are content-addressed: `tenants/<tenant_id>/blobs/sha256/<aa>/<bb>/<sha256>` where `<aa>` is the first two hex chars and `<bb>` the next two. Blobs are deduplicated within a tenant by `(tenant_id, sha256)` and reference-counted by `blobs.refcount` (archives referencing the blob).
- Artifacts are never content-addressed across IDs: each artifact has its own directory keyed by `artifact_id`, so provenance and ownership are unambiguous. Identical artifact bytes may exist under different artifact IDs (e.g., two exports); this is intentional for auditability.
- Temp directories are per job and per tenant; a job's temp directory is removed on success/failure/cancel unless a checkpoint references files needed for resume. Orphan temp directories older than 24 h are removed by the reaper.
- No client-supplied path ever reaches the filesystem: archive sources are validated against roots; artifact filenames are server-generated; artifact reads resolve through SQLite `storage_key` and reject any key that does not match the expected prefix or contains `..`.

### 4.5 Retention policy

| Class | Expiry | Use |
| --- | --- | --- |
| `ephemeral` | `created_at + 24 h` | Validation reports, previews, transient outputs |
| `standard` | `created_at + 30 d` | Corpus JSONL, quality/dedup reports, dataset exports/manifests |
| `pinned` | `null` (no automatic expiry) | User-pinned datasets/reports; deleted only by explicit API/CLI or tenant deletion |

Rules:

- `expires_at` is computed at commit: `ephemeral` → +24 h, `standard` → +30 d, `pinned` → `null`.
- The reaper runs hourly (and on startup): it marks artifacts with `expires_at <= now` as deleted (`deleted_at = now`), removes their files and provenance sidecars, and decrements usage counters. Reads of expired/deleted artifacts return `E_ARTIFACT_EXPIRED`.
- `pinned` artifacts count toward tenant/agent quotas and are never auto-deleted; deleting a tenant cascades to its artifacts and blobs (operator action).
- Job temp files are not artifacts and are removed on finish/cancel or after 24 h if orphaned.
- Blob GC: when an archive is deleted (soft delete + purge) its `blobs.refcount` is decremented; blobs with `refcount = 0` and no archive references are removed by the reaper after a 24 h grace period.
- Audit events are retained 90 days; logs are rotated daily and retained 14 days by default (operator-configurable).

### 4.6 Provenance sidecar

Every artifact directory contains `provenance.json` with the same `Provenance` object stored in `artifacts.provenance_json`:

```json
{
  "schema": "moon-warc.provenance/1",
  "tool": "extract_content",
  "tool_version": "0.9.0",
  "contract_version": "moon-warc.mcp/1",
  "engine_version": "0.9.0",
  "moon_warc_version": "0.8.8",
  "adapter": "cli",
  "request_id": "req_01JFB2Q9X7K3M4N5P6Q7R8S9T0",
  "tenant_id": "local",
  "agent_id": "local",
  "archive_id": "arc_01JFB2Q9X7K3M4N5P6Q7R8S9T0",
  "archive_sha256": "sha256:2f8c...",
  "job_id": "job_01JFB2Q9X7K3M4N5P6Q7R8S9T0",
  "artifact_ids": ["art_01JFB2Q9X7K3M4N5P6Q7R8S9T0"],
  "inputs_hash": "sha256:9a7c...",
  "generated_at": "2026-12-24T15:30:01.200Z",
  "source_commit": "7735bd7",
  "content_trust": "untrusted"
}
```

The sidecar is written atomically before the SQLite row is committed; if the sidecar is missing on read, the Artifact Service falls back to `artifacts.provenance_json` and logs a warning.

## 5. SQLite metadata schema

### 5.1 Connection pragmas

```sql
PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;
PRAGMA busy_timeout = 5000;
PRAGMA synchronous = NORMAL;
PRAGMA temp_store = MEMORY;
```

- One database file per `MOON_WARC_HOME`: `metadata.sqlite3`.
- Schema version is tracked in `schema_migrations`; migrations are forward-only, numbered, and applied in a transaction at startup.
- All application queries use prepared statements with bound parameters (no string interpolation of user input).
- Long-running reads use a separate connection or short transactions; write transactions are kept short and use `BEGIN IMMEDIATE` to avoid `SQLITE_BUSY` upgrade deadlocks.

### 5.2 DDL

```sql
CREATE TABLE schema_migrations (
  version INTEGER PRIMARY KEY,
  applied_at TEXT NOT NULL
);

CREATE TABLE tenants (
  tenant_id TEXT PRIMARY KEY,
  display_name TEXT,
  quota_bytes INTEGER NOT NULL DEFAULT 10737418240,
  created_at TEXT NOT NULL
);

CREATE TABLE agents (
  tenant_id TEXT NOT NULL REFERENCES tenants(tenant_id) ON DELETE CASCADE,
  agent_id TEXT NOT NULL,
  display_name TEXT,
  quota_bytes INTEGER NOT NULL DEFAULT 4294967296,
  created_at TEXT NOT NULL,
  PRIMARY KEY (tenant_id, agent_id)
);

CREATE TABLE tokens (
  token_id TEXT PRIMARY KEY,
  token_hash TEXT NOT NULL UNIQUE,       -- SHA-256 hex of the bearer token; never the raw token
  tenant_id TEXT NOT NULL,
  agent_id TEXT NOT NULL,
  scopes TEXT NOT NULL,                  -- JSON array of Scope strings
  created_at TEXT NOT NULL,
  expires_at TEXT,
  revoked_at TEXT,
  last_used_at TEXT,
  FOREIGN KEY (tenant_id, agent_id) REFERENCES agents(tenant_id, agent_id) ON DELETE CASCADE
);
CREATE INDEX idx_tokens_tenant ON tokens(tenant_id, agent_id);

CREATE TABLE archives (
  archive_id TEXT PRIMARY KEY,
  tenant_id TEXT NOT NULL REFERENCES tenants(tenant_id) ON DELETE CASCADE,
  owner_agent_id TEXT NOT NULL,
  visibility TEXT NOT NULL CHECK (visibility IN ('private', 'tenant')),
  sha256 TEXT NOT NULL,
  size_bytes INTEGER NOT NULL,
  format TEXT NOT NULL CHECK (format IN ('warc', 'warc.gz', 'wacz')),
  source_kind TEXT NOT NULL CHECK (source_kind IN ('path', 'url')),
  source_json TEXT NOT NULL,
  title TEXT,
  metadata_json TEXT NOT NULL DEFAULT '{}',
  indexed_at TEXT,
  indexed_sha256 TEXT,
  indexed_records INTEGER,
  created_at TEXT NOT NULL,
  deleted_at TEXT,
  UNIQUE (tenant_id, owner_agent_id, sha256, size_bytes),
  FOREIGN KEY (tenant_id, owner_agent_id) REFERENCES agents(tenant_id, agent_id)
);
CREATE INDEX idx_archives_tenant ON archives(tenant_id, owner_agent_id, created_at);
CREATE INDEX idx_archives_sha ON archives(tenant_id, sha256);

CREATE TABLE blobs (
  tenant_id TEXT NOT NULL,
  sha256 TEXT NOT NULL,
  size_bytes INTEGER NOT NULL,
  refcount INTEGER NOT NULL DEFAULT 0,
  created_at TEXT NOT NULL,
  PRIMARY KEY (tenant_id, sha256)
);

CREATE TABLE snapshots (
  archive_id TEXT NOT NULL REFERENCES archives(archive_id) ON DELETE CASCADE,
  snapshot_id TEXT NOT NULL,
  surt TEXT NOT NULL,
  url TEXT NOT NULL,
  timestamp TEXT NOT NULL,               -- normalized 17-digit string
  record_type TEXT NOT NULL,
  http_status INTEGER,
  mime TEXT,
  digest TEXT,
  offset INTEGER NOT NULL,                -- logical (decompressed) WARC stream offset
  length INTEGER NOT NULL,                -- record_length in the logical WARC stream
  record_id TEXT,
  PRIMARY KEY (archive_id, snapshot_id)
);
CREATE INDEX idx_snapshots_surt ON snapshots(archive_id, surt, timestamp);
CREATE INDEX idx_snapshots_time ON snapshots(archive_id, timestamp, surt);
CREATE INDEX idx_snapshots_url ON snapshots(archive_id, url, timestamp);

CREATE TABLE jobs (
  job_id TEXT PRIMARY KEY,
  tenant_id TEXT NOT NULL,
  agent_id TEXT NOT NULL,
  tool_name TEXT NOT NULL,
  archive_id TEXT,
  state TEXT NOT NULL CHECK (state IN ('queued', 'running', 'cancelling', 'interrupted', 'succeeded', 'failed', 'cancelled')),
  attempt INTEGER NOT NULL DEFAULT 0,
  max_attempts INTEGER NOT NULL DEFAULT 3,
  priority INTEGER NOT NULL DEFAULT 0,
  progress_json TEXT NOT NULL DEFAULT '{}',
  request_json TEXT NOT NULL,
  request_hash TEXT NOT NULL,
  idempotency_key TEXT,
  checkpoint_json TEXT,
  result_json TEXT,
  error_json TEXT,
  cancel_requested_at TEXT,
  cancel_reason TEXT,
  lease_owner TEXT,
  lease_expires_at TEXT,
  heartbeat_at TEXT,
  created_at TEXT NOT NULL,
  started_at TEXT,
  updated_at TEXT NOT NULL,
  finished_at TEXT,
  FOREIGN KEY (tenant_id, agent_id) REFERENCES agents(tenant_id, agent_id),
  FOREIGN KEY (archive_id) REFERENCES archives(archive_id)
);
CREATE INDEX idx_jobs_queue ON jobs(state, priority DESC, created_at, job_id);
CREATE INDEX idx_jobs_tenant ON jobs(tenant_id, agent_id, created_at);
CREATE INDEX idx_jobs_idem ON jobs(tenant_id, agent_id, tool_name, idempotency_key);
CREATE INDEX idx_jobs_lease ON jobs(state, lease_expires_at);

CREATE TABLE job_attempts (
  job_id TEXT NOT NULL REFERENCES jobs(job_id) ON DELETE CASCADE,
  attempt INTEGER NOT NULL,
  state TEXT NOT NULL,
  worker_id TEXT,
  started_at TEXT NOT NULL,
  finished_at TEXT,
  error_json TEXT,
  PRIMARY KEY (job_id, attempt)
);

CREATE TABLE artifacts (
  artifact_id TEXT PRIMARY KEY,
  tenant_id TEXT NOT NULL,
  agent_id TEXT NOT NULL,
  job_id TEXT REFERENCES jobs(job_id) ON DELETE SET NULL,
  archive_id TEXT REFERENCES archives(archive_id) ON DELETE SET NULL,
  kind TEXT NOT NULL,
  media_type TEXT NOT NULL,
  encoding TEXT NOT NULL DEFAULT 'identity' CHECK (encoding IN ('identity', 'gzip')),
  filename TEXT NOT NULL,
  storage_key TEXT NOT NULL,
  size_bytes INTEGER NOT NULL,
  sha256 TEXT NOT NULL,
  retention_class TEXT NOT NULL CHECK (retention_class IN ('ephemeral', 'standard', 'pinned')),
  visibility TEXT NOT NULL DEFAULT 'private' CHECK (visibility IN ('private', 'tenant')),
  partial INTEGER NOT NULL DEFAULT 0,
  provenance_json TEXT NOT NULL,
  created_at TEXT NOT NULL,
  expires_at TEXT,
  deleted_at TEXT,
  FOREIGN KEY (tenant_id, agent_id) REFERENCES agents(tenant_id, agent_id)
);
CREATE INDEX idx_artifacts_job ON artifacts(job_id);
CREATE INDEX idx_artifacts_archive ON artifacts(archive_id);
CREATE INDEX idx_artifacts_expiry ON artifacts(expires_at) WHERE deleted_at IS NULL;
CREATE INDEX idx_artifacts_tenant ON artifacts(tenant_id, agent_id, created_at);

CREATE TABLE idempotency_keys (
  tenant_id TEXT NOT NULL,
  agent_id TEXT NOT NULL,
  tool_name TEXT NOT NULL,
  idempotency_key TEXT NOT NULL,
  request_hash TEXT NOT NULL,
  job_id TEXT,
  response_json TEXT,
  created_at TEXT NOT NULL,
  expires_at TEXT NOT NULL,
  PRIMARY KEY (tenant_id, agent_id, tool_name, idempotency_key)
);
CREATE INDEX idx_idem_expiry ON idempotency_keys(expires_at);

CREATE TABLE audit_events (
  event_id TEXT PRIMARY KEY,
  tenant_id TEXT NOT NULL,
  agent_id TEXT NOT NULL,
  request_id TEXT,
  tool_name TEXT,
  action TEXT NOT NULL,
  target_type TEXT,
  target_id TEXT,
  outcome TEXT NOT NULL,
  error_code TEXT,
  detail_json TEXT,
  created_at TEXT NOT NULL
);
CREATE INDEX idx_audit_tenant_time ON audit_events(tenant_id, created_at);
```

Notes:

- `snapshots.timestamp` is normalized to 17 digits (`YYYYMMDDhhmmssSSS`) for lexicographic range comparisons; the original 14-digit timestamp is preserved in `url`/`digest` metadata as needed. If the source CDXJ timestamp is 14 digits, pad with `000`.
- `jobs.request_json` stores the canonical semantic request (no control fields); `request_hash` is its SHA-256.
- `artifacts.storage_key` is `tenants/<tenant_id>/artifacts/<artifact_id>/<filename>`; the Artifact Service validates this prefix before opening any file.
- `tokens.token_hash` is `SHA-256(token)` hex; raw tokens are never stored. Token comparison uses a constant-time comparison of hashes after lookup.
- `audit_events.detail_json` MUST NOT contain bearer tokens, raw archive bytes, or extracted text; it may contain IDs, counts, error codes, and sanitized summaries.

### 5.3 Transaction boundaries

| Operation | Transaction contents |
| --- | --- |
| Register archive | `INSERT blobs` (or increment refcount) + `INSERT archives` + `INSERT audit_events` |
| Submit job | idempotency check/insert + `INSERT jobs` + `INSERT audit_events` |
| Claim job | `UPDATE jobs ... RETURNING` + `INSERT job_attempts` |
| Heartbeat | lease-checked `UPDATE jobs SET heartbeat_at, lease_expires_at` |
| Checkpoint | lease-checked `UPDATE jobs SET checkpoint_json, progress_json, updated_at` |
| Commit artifact | `INSERT artifacts` + usage counters + `UPDATE jobs SET state='succeeded', result_json, finished_at` (for the final artifact of a job) |
| Cancel | `UPDATE jobs SET state, cancel_requested_at, cancel_reason, finished_at` + `INSERT audit_events` |
| Resume | `UPDATE jobs SET state='queued', ...` + `INSERT audit_events` |
| Expire artifact | `UPDATE artifacts SET deleted_at` + usage counter decrement |

### 5.4 Job claim query

```sql
BEGIN IMMEDIATE;

UPDATE jobs
SET state = 'running',
    attempt = attempt + 1,
    lease_owner = :worker_id,
    lease_expires_at = :now_plus_90s,
    heartbeat_at = :now,
    started_at = COALESCE(started_at, :now),
    updated_at = :now
WHERE job_id = (
  SELECT j.job_id
  FROM jobs j
  WHERE j.state = 'queued'
    AND (SELECT COUNT(*) FROM jobs r
         WHERE r.state = 'running' AND r.agent_id = j.agent_id) < :max_per_agent
    AND (SELECT COUNT(*) FROM jobs r
         WHERE r.state = 'running' AND r.tenant_id = j.tenant_id) < :max_per_tenant
  ORDER BY j.priority DESC, j.created_at ASC, j.job_id ASC
  LIMIT 1
)
RETURNING *;

INSERT INTO job_attempts (job_id, attempt, state, worker_id, started_at)
SELECT job_id, attempt, 'running', lease_owner, :now FROM jobs WHERE lease_owner = :worker_id AND state = 'running' AND heartbeat_at = :now;

COMMIT;
```

The worker MUST verify the `RETURNING` row before starting work. If no row is returned, the queue is empty or concurrency limits are reached; the worker sleeps 250 ms and retries.

### 5.5 Lease-checked updates

Every worker write after claim MUST include the lease predicate:

```sql
UPDATE jobs
SET progress_json = :progress, updated_at = :now
WHERE job_id = :job_id AND lease_owner = :worker_id AND state IN ('running', 'cancelling');
```

If `changes() == 0`, the worker lost the lease (reaped, cancelled, or superseded) and MUST stop, kill its child process, and discard uncommitted output.

## 6. Crash recovery and garbage collection

On startup and every 30 s, the reaper runs:

1. **Expired leases:** `UPDATE jobs SET state='interrupted', lease_owner=NULL, lease_expires_at=NULL, updated_at=:now WHERE state='running' AND lease_expires_at < :now`. The job remains resumable.
2. **Stuck cancelling:** `UPDATE jobs SET state='cancelled', finished_at=:now WHERE state='cancelling' AND cancel_requested_at < :now_minus_60s` (worker died during cancellation); partial artifacts are deleted.
3. **Expired artifacts:** select `artifacts` where `deleted_at IS NULL AND expires_at IS NOT NULL AND expires_at <= :now`; delete files and sidecars, mark `deleted_at`, decrement usage counters.
4. **Partial artifacts:** delete artifacts with `partial = 1` whose job is terminal or older than 24 h.
5. **Orphan temp dirs:** remove `tenants/*/tmp/*` directories older than 24 h that are not referenced by a resumable job checkpoint.
6. **Orphan blobs:** remove blobs with `refcount = 0` and `created_at < now - 24h` that are not referenced by any archive row.
7. **Expired idempotency keys:** delete `idempotency_keys` where `expires_at <= :now`.
8. **Expired jobs:** purge terminal jobs with `finished_at < now - 30d` and their `job_attempts`; artifacts keep `job_id = NULL` via `ON DELETE SET NULL`.
9. **Expired audit events:** delete `audit_events` older than 90 days.

The reaper is idempotent and safe to run concurrently with workers; it uses short `BEGIN IMMEDIATE` transactions per batch (batch size ≤ 100 rows).

## 7. Multi-agent ownership and visibility

| Resource | Owner | Visibility | Read by other agent (same tenant) | Mutate by other agent (same tenant) | Cross-tenant |
| --- | --- | --- | --- | --- | --- |
| Archive | `owner_agent_id` | `private` (default) or `tenant` | `private` → `E_FORBIDDEN`; `tenant` → allowed with `read` scope | `E_FORBIDDEN` (only owner/admin) | `E_NOT_FOUND` |
| Job | `agent_id` | private to owner | `E_FORBIDDEN` | `E_FORBIDDEN` (cancel only owner/admin) | `E_NOT_FOUND` |
| Artifact | `agent_id` | `private` (default) or `tenant` | `private` → `E_FORBIDDEN`; `tenant` → allowed with `read` scope | `E_FORBIDDEN` (delete only owner/admin) | `E_NOT_FOUND` |
| Snapshot index | derived from archive | inherits archive visibility | inherits archive visibility | n/a | `E_NOT_FOUND` |
| Token | `tenant_id`, `agent_id` | admin only | n/a | n/a | n/a |

Rules:

- Every SQL query for archives, jobs, artifacts, and snapshots MUST include `tenant_id = :ctx.tenant_id` (directly or via a join to `archives`), and MUST check `agent_id`/visibility before returning data.
- Cross-tenant lookups return `E_NOT_FOUND` (never `E_FORBIDDEN`) to avoid existence disclosure.
- Same-tenant private resources return `E_FORBIDDEN` for reads/mutations by another agent.
- `admin` scope may read/delete within its tenant but is not exposed through the 12 tools in v0.9.
- Local stdio with the default `tenant_id = "local"`, `agent_id = "local"` has one agent; multi-agent isolation is tested with three distinct `MOON_WARC_AGENT_ID` values sharing one `MOON_WARC_HOME` (logical isolation) and with three remote tokens (transport-enforced isolation). Filesystem permissions are the same OS user in local mode; see [threat-model.md](threat-model.md) §4.4 for the residual risk.

## 8. Worked examples

### 8.1 Idempotent retry

1. Client calls `extract_content` with `idempotency_key = "task-corpus-001-extract"`; server creates `job_A`, returns `accepted` with `job_A`.
2. Host times out and retries the same call with the same key and arguments.
3. Server finds `(tenant, agent, "extract_content", key)` with the same `request_hash`, returns the existing `job_A` handle (or waits up to `wait_seconds`); no second job is created.
4. `job_A` succeeds; the retry returns `status: "completed"` with the stored result and `provenance.idempotency_replayed = true`; the corpus artifact exists once.

### 8.2 Cancel and resume

1. `extract_content` job `job_B` is `running` at 24% (120/500 records).
2. Client calls `cancel_job(job_B, grace_seconds=5)`. State becomes `cancelling`; the worker stops at the next boundary, kills the CLI child, deletes partial artifacts, keeps the checkpoint (`records_processed: 120`), and sets `cancelled`.
3. Client calls `extract_content` again with the same `idempotency_key` and `resume: true`. The server verifies the request hash, transitions `job_B` to `queued`, and the next claim increments `attempt` to 2.
4. The worker resumes from the checkpoint (phase-level or record-level depending on adapter support) and commits the final corpus artifact once.

### 8.3 Artifact layout

```text
~/.moon-warc/
  metadata.sqlite3
  tenants/local/
    blobs/sha256/2f/8c/2f8c1d0e...a3b4c5
    artifacts/art_01JFB2Q9X7K3M4N5P6Q7R8S9T0/
      corpus.jsonl
      provenance.json
    artifacts/art_01JFB2Q9X7K3M4N5P6Q7R8S9T1/
      report.json
      provenance.json
    tmp/job_01JFB2Q9X7K3M4N5P6Q7R8S9T0/
```

## 9. Related documents

- [Application API](application-api.md) — service methods, error codes, limits, idempotency rules.
- [Tool schemas](tools.md) — `get_job_status`, `cancel_job`, and job-capable tool inputs/outputs.
- [Threat model](threat-model.md) — duplicate execution, path jail, multi-agent isolation, quotas.
- [Acceptance metrics](acceptance-metrics.md) — job/artifact/idempotency/isolation tests.
- [ARCHITECTURE.md](../ARCHITECTURE.md) — MoonBit Core and CLI behavior.
