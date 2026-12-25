# v0.9 MCP Adversarial Audit (Read-Only)

- **Target:** `XinOrigin/moon-warc` `main` at `1a3662e` (v0.9.0)
- **Mode:** read-only source audit + local probes; no `mcp/src` or CLI source changes were made.
- **Scope:** Streamable HTTP transport, bearer auth/token lifecycle, config, engine, services (`archive`, `search`, `replay`, `corpus`, `jobs`, `artifacts`, `provenance`, `helpers`), tools (`registry`, `envelope`, `schemas`), SQLite store/migrations, CLI adapter, and the v0.9 CLI `extract`/`snapshot`/`index`/`export` paths.
- **Severity definitions:** `docs/mcp/acceptance-metrics.md` §7 (P0 = security boundary bypass, data loss/corruption, server crash on untrusted input, cross-tenant/agent exposure, auth bypass, injection, secret leak, duplicate execution causing corruption; P1 = broken core workflow/tool contract, wrong validation/verification result, missing provenance, budget not enforced causing DoS, idempotency violation, data silently dropped; P2 = cosmetic/docs/edge-case/performance).
- **Known open defects:** D1–D12 from the gate evidence (`mcp/acceptance/{provenance,security,budgets,errors,retention}.json`) are **not duplicated** as new findings; overlaps are listed in §4.

## 1. Summary

| Severity | Count | IDs |
| --- | ---: | --- |
| P0 | 1 | AUD-01 |
| P1 | 10 | AUD-02 … AUD-11 |
| P2 | 36 | AUD-12 … AUD-47 |

**Status (2026-12-25):** AUD-12 … AUD-47 are fixed in the P2 remediation PR (implementation, contract docs, and tests in `mcp/tests/aud-p2.test.mjs`); see each finding's **Status** line.

**Highest-risk findings:** concurrent `register_archive` can delete a shared blob (AUD-01, P0); `validate_archive` async/wait_seconds=0 jobs never run and consume concurrency slots (AUD-02, P1); `cancel_job` cannot cancel synchronous `validate_archive` (AUD-03, P1); `MOON_WARC_HTTP_TOKEN` is passed to the CLI child environment (AUD-04, P1); corpus artifact gzip decompression is unbounded (AUD-05, P1); a post-commit audit failure deletes committed job artifacts (AUD-06, P1); HTTP rate limits are bypassable with JSON-RPC batches (AUD-07, P1); unauthenticated HTTP auth failures are not rate-limited and write unbounded audit rows (AUD-08, P1); SSRF IP classification misses IPv6 transition/site-local ranges (AUD-09, P1); archive-source quality analysis silently caps extraction at 100k documents (AUD-10, P1); sync validate lease expiry is overwritten by completion (AUD-11, P1).

## 2. Verification performed

- `cd mcp && npm ci --no-audit --no-fund` — 98 packages installed.
- `cd mcp && npm run build` — succeeded.
- `cd mcp && node scripts/run-tests.mjs` — **158 tests, 134 pass, 3 fail, 4 skipped, 17 todo** (55.4 s). The 3 failures are environment-related: only the debug CLI was built, while the tests expect the release binary (`_build/native/release/.../moon-warc`); G8.1 also falls back to `0.8.8` when `CLI_BIN --version` fails, while the debug CLI reports `0.9.0`. The 17 todo tests are the expected open-defect gates (D1/D2/D4/D5/D6/D7/D11/D12 etc.).
- Local probes were run from `~/.capy/work/audit/` (outside the repository; not committed). Key outputs are quoted in each finding. The debug CLI used for CLI probes was `_build/native/debug/build/cmd/moon-warc/moon-warc.exe` built at `1a3662e`.
- `python3 tools/gates/check_docs.py` — passed after adding this file.

## 3. Findings

### AUD-01 — P0 — Concurrent `register_archive` can delete the shared blob

**Status:** fixed — blob placement is serialized per `(tenant_id, sha256)` with atomic link-if-absent, cleanup only unlinks an unreferenced blob it created, and concurrent unique-constraint conflicts resolve to the committed archive. Regression test: `mcp/tests/audit-fixes.test.mjs` (AUD-01).

**Location:** `mcp/src/services/archive.ts:306-376` (new-archive path); same pattern at `mcp/src/services/archive.ts:230-300` (restore-deleted path).

**What happens:** `register()` checks `stat(blobPath)` (`blobExists`), then renames the temp file to `blobPath`, then inserts the archive row in a transaction. Two concurrent registrations of the same content (same agent, with or without the same idempotency key) can both observe `blobExists === false` and both rename to the same `blobPath`. One transaction then fails on `UNIQUE (tenant_id, owner_agent_id, sha256, size_bytes)`; its catch block runs `unlink(blobPath)` because `blobCreated` is true (`archive.ts:371-375`), deleting the blob that the successful call just committed. The successful archive row now points at a missing blob.

**Repro (deterministic):** monkey-patch `fs.promises.rename` (with `syncBuiltinESMExports()`) to barrier the two blob renames, then call `engine.archive.register()` twice concurrently for two identical 1 MiB WARC files:

```text
BLOB_RENAME_CALLS 2
RESULTS [
  'ok:arc_06HASNZABFWXZ5MY39DXXD5C1W:dedup=false',
  'err:E_INTERNAL:UNIQUE constraint failed: archives.tenant_id, archives.owner_agent_id, archives.sha256, archives.size_bytes'
]
ARCHIVES 1 BLOB_EXISTS [ false ] INSPECT_ERR E_INTERNAL: Archive blob is missing from the managed store.
```

**Repro (natural race):** 64 MiB identical files, 5 trials without an idempotency key: trial 0 produced `E_INTERNAL UNIQUE constraint`, `blobExists=false`, `inspectErr E_INTERNAL: Archive blob is missing from the managed store.` (1/5). With the same idempotency key (`idem-race-key-0001`), 4 trials: trial 0 produced the same missing-blob result (1/4); the other trials returned `dedup=true` for both calls.

**Impact:** data corruption/loss: the archive row is committed but its blob is gone; subsequent `inspect_archive`, `validate_archive`, `search_snapshots`, `get_snapshot`, `extract_content`, etc. fail with `E_INTERNAL`/`E_ARCHIVE_CORRUPT`. The race also violates the idempotency contract (same key should return the existing archive/result, not `E_INTERNAL`).

**Fix:**
1. Serialize blob creation + archive insert per `(tenant_id, sha256)` (in-process lock and/or a `BEGIN IMMEDIATE` transaction that performs the `blobs` upsert and `archives` insert before/with the rename; if the unique constraint fires, return the existing archive/dedup result or the idempotent replay).
2. Never unlink `blobPath` on a transaction failure unless this call **exclusively** created the blob and no `archives` row references it. Prefer leaving cleanup to the blob GC (after fixing AUD-14) or check `blobs.refcount`/archive references before unlinking.
3. Move the idempotency lookup/insert inside the same transaction as the archive insert so concurrent same-key calls serialize and the loser returns the winner's result.
4. Apply the same fix to the restore-deleted path (`archive.ts:230-300`), which has the same `blobExists`/rename/unlink race.

---

### AUD-02 — P1 — `validate_archive` async / `wait_seconds: 0` jobs never run and consume concurrency slots

**Location:** `mcp/src/services/archive.ts:579-581` (returns `accepted` before `executeValidate`); `mcp/src/services/jobs.ts:220-242` (worker claims only registered `toolNames`); `mcp/src/services/jobs.ts:293-304` (only `extract_content`, `analyze_corpus_quality`, `deduplicate_corpus`, `export_dataset` executors are registered); `mcp/src/services/jobs.ts:535-556` (active-job count includes `queued`).

**What happens:** `validate_archive` with `async: true` or `wait_seconds: 0` creates a queued job and returns `accepted`, but no executor is registered for `validate_archive`. `workerLoop()` only claims jobs whose `tool_name` is in `this.executors.keys()`, so the job stays `queued` forever with `attempt: 0`. Because `countActiveJobs()` counts `queued` jobs, two such calls fill the per-agent concurrency limit (2) and block all other job-capable tools for that agent.

**Repro:** `probe_async_validate.mjs` (register sample archive, then):

```text
VALIDATE_ASYNC accepted job_06HASPVY99JC7YZVK38DGM1Q1R queued
AFTER_800MS queued attempt 0
VALIDATE_WAIT0 accepted job_06HASPW1DHKFYHQH82RYGWFQVG queued
WAIT0_AFTER_300MS queued attempt 0
EXTRACT_AFTER_ASYNC_VALIDATE_ERR E_RATE_LIMITED Agent job concurrency limit exceeded.
```

**Impact:** broken core workflow/tool contract (job-capable tool never completes; `get_job_status` polls forever) and DoS (queued stuck jobs consume agent/tenant concurrency slots and block `extract_content`/`export_dataset`/etc.).

**Fix:** either register a `validate_archive` job executor (so the worker claims and runs it with lease/heartbeat/cancel support), or reject `async: true` / `wait_seconds: 0` for `validate_archive` with `E_INVALID_ARGUMENT` until async validation is supported. Also ensure only executable queued jobs count toward concurrency, or release/expire non-executable queued jobs.

---

### AUD-03 — P1 — `cancel_job` cannot cancel synchronous `validate_archive`

**Status:** fixed — sync `validate_archive` registers an abortable active run, passes the combined job signal to the adapter, and `cancel_job` transitions it to `cancelled`; completion is lease/state conditional. Regression test: `mcp/tests/audit-fixes.test.mjs` (AUD-03).

**Location:** `mcp/src/services/archive.ts:635-638` (`startSync` sets `lease_owner = "sync-worker"`; adapter receives `ctx.signal`, not a job abort signal); `mcp/src/services/archive.ts:731-742` (`completeSync` unconditionally sets `succeeded`); `mcp/src/services/jobs.ts:611-646` (`startSync`); `mcp/src/services/jobs.ts:648-671` (`completeSync`); `mcp/src/services/jobs.ts:790-869` (`cancel` only aborts `activeRuns` entries, which sync validate never registers).

**What happens:** a synchronous `validate_archive` job is visible as `running` with `lease_owner = "sync-worker"`, but it is not in `JobServiceImpl.activeRuns`. `cancel_job` transitions it to `cancelling`, returns `state: "cancelling"` with `poll_after_ms: 500`, but does not abort the adapter or signal the running validation. The validation completes and `completeSync()` overwrites the job to `succeeded`; the adapter's `options.signal` is never aborted.

**Repro:** `probe2.mjs` (monkey-patch `adapter.validate` to delay 1.2 s, start sync validate with `wait_seconds: 60`, call `cancel_job` with `grace_seconds: 1`):

```text
A_RUNNING job_06HASNJE6BASJHBW1MHQGAN08M sync-worker
A_CANCEL_RESULT cancelling false 500
A_VALIDATE_RESULT completed job_06HASNJE6BASJHBW1MHQGAN08M
A_JOB_AFTER succeeded adapter_signal_aborted null
```

**Impact:** broken core workflow/tool contract: `cancel_job` reports `cancelling` but the job cannot be cancelled; callers polling `get_job_status` see `succeeded` after cancellation; long-running validation cannot be stopped.

**Fix:** register sync validate in `activeRuns` with an `AbortController` (or route sync validate through the worker lease path), pass the job abort signal to `adapter.validate`, and make `completeSync`/`failSync` conditional on the expected state/attempt/lease (e.g., `WHERE job_id = ? AND attempt = ? AND state = 'running'`). If cancellation won, mark the job `cancelled` and discard any report artifact.

---

### AUD-04 — P1 — `MOON_WARC_HTTP_TOKEN` is passed to the CLI child environment

**Location:** `mcp/src/adapter/cli.ts:67-91` (`minimalEnv()` copies every `MOON_WARC_*` variable); `mcp/src/config.ts:348` (`httpToken: env.MOON_WARC_HTTP_TOKEN`); contract `docs/mcp/application-api.md:1188` ("Minimal environment: `PATH`, `HOME`, `TMPDIR`, `LANG=C.UTF-8`, and explicit `MOON_WARC_*` variables. Never pass bearer tokens, API keys, or unrelated host environment variables to the child.").

**What happens:** `minimalEnv()` starts with `PATH`, `HOME`, `TMPDIR`, `LANG`, then loops over `process.env` and copies every key starting with `MOON_WARC_`. In HTTP mode `MOON_WARC_HTTP_TOKEN` is a bearer token; it is therefore present in every CLI child process environment (`inspect`, `validate`, `index`, `snapshot`, `extract`, `dedup`, `quality`, `export`).

**Repro:** `probe_env.mjs` sets `MOON_WARC_HTTP_TOKEN=mwc_SUPERSECRETTOKENVALUE1234567890` (dummy) and `MOON_WARC_BIN` to a fake CLI that dumps `env` to `/tmp/mwaudit-env-leak.txt`, then calls `inspect_archive`:

```text
TOKEN_IN_CHILD_ENV true
CHILD_ENV_MOON_WARC_LINES [
  'MOON_WARC_HTTP_TOKEN',
  'MOON_WARC_BIN',
  'MOON_WARC_MCP_LOG_LEVEL',
  'MOON_WARC_ROOTS',
  'MOON_WARC_HOME'
]
```

**Impact:** secret leakage into a child process that parses untrusted archive bytes; violates the explicit "Never pass bearer tokens" contract and T13 secret-hygiene requirements. Any CLI crash dump, wrapper, or future CLI logging could expose the token.

**Fix:** build the child environment from an explicit allowlist (`PATH`, `HOME`, `TMPDIR`, `LANG`, `MOON_HOME` for moon-run, and only safe `MOON_WARC_*` variables actually needed by the CLI — currently none). Never copy `MOON_WARC_HTTP_TOKEN` or any `*TOKEN*`/`*SECRET*`/`*KEY*` variable. Add a test asserting the child env does not contain `MOON_WARC_HTTP_TOKEN`.

---

### AUD-05 — P1 — Unbounded gzip decompression of corpus artifacts (`materializeCorpus`)

**Status:** fixed — `materializeCorpus` enforces the `MAX_DECOMPRESSED_BYTES` budget before and during gzip decompression and returns `E_LIMIT_EXCEEDED`. Regression test: `mcp/tests/audit-fixes.test.mjs` (AUD-05).

**Location:** `mcp/src/services/corpus.ts:337-363` (`createReadStream(filePath) -> createGunzip() -> createWriteStream(dest)` with no output byte cap); related known defect D3 (`MAX_DECOMPRESSED_BYTES` 8 GiB cumulative not implemented), but this is a distinct corpus-artifact decompression path with no cap at all.

**What happens:** `materializeCorpus()` decompresses a `corpus_jsonl` artifact whenever `artifact.encoding === "gzip"` or the filename ends in `.gz`. The pipeline has no output limit, no cumulative budget, and no abort signal. A small gzip artifact can expand to an arbitrarily large temp file under `$MOON_WARC_HOME/tenants/<tenant>/tmp/<job_id>/input.jsonl`, filling disk and consuming CPU/memory in the CLI quality/dedup/export step that follows.

**Repro:** `probe2.mjs` creates a 172,899-byte gzip artifact containing ~64.5 MB of JSONL, calls `engine.corpus.materializeCorpus()`:

```text
B_ARTIFACT_COMPRESSED_BYTES 172899 DECOMPRESSED_BYTES 64500000 RATIO 373.1
```

**Impact:** budget not enforced causing DoS (disk fill / CPU exhaustion) from a small artifact; violates `MAX_DECOMPRESSED_BYTES` and T3/T12 controls.

**Fix:** stream through a byte-counting transform and abort with `E_LIMIT_EXCEEDED` (`details: { limit: "MAX_DECOMPRESSED_BYTES", max, actual }`) once the configured cap is exceeded; pass the job abort signal; enforce the cumulative decompression budget across the job (D3). Also enforce the cap before the CLI reads the materialized file.

---

### AUD-06 — P1 — Post-commit audit failure deletes committed job artifacts

**Status:** fixed — after the job completion transaction commits, completion audit failures are logged warnings and never trigger artifact deletion. Regression test: `mcp/tests/audit-fixes.test.mjs` (AUD-06).

**Location:** `mcp/src/services/jobs.ts:365-403`: `completeJobLease()` commits `state = 'succeeded'` and the result JSON (`367-385`), then `writeAudit()` runs outside the transaction (`394-401`); the surrounding `catch` calls `deleteArtifacts(createdArtifacts, ctx)` (`403-404`).

**What happens:** if the audit insert throws after the job completion transaction commits (e.g., SQLite busy/disk full), `runJob()` enters the catch block and deletes every artifact created by the job. `failJobLease()` then returns false because the job is already `succeeded`, so the job remains `succeeded` with a result referencing deleted artifacts. `listArtifactsByJob()` filters `deleted_at IS NULL`, so the artifacts disappear.

**Repro:** `probe_audit_failure.mjs` monkey-patches `store.insertAudit` to throw once for `action === "complete_job"` on `extract_content`, then runs `extract_content`:

```text
EXTRACT_RESULT {
  status: 'completed',
  job_id: 'job_06HASQ3HG5B5RKYN61GK777YG0',
  artifact: 'art_06HASQ3J0B7R66Z1CQFV0JHRMG'
} ERR null
JOB_STATE succeeded result_json_has_artifact true
ARTIFACTS_AFTER []
```

**Impact:** data loss: a succeeded job's result references artifacts that were deleted; violates atomic artifact commit and provenance/result consistency. (P0 under a strict "data loss" reading; classified P1 because it requires an audit-write failure.)

**Fix:** write the completion audit row inside the same transaction as `completeJobLease()` (or track a `completed` flag and never delete artifacts after the completion commit). Treat post-commit audit failures as logged warnings, not as job failures; ensure the job result and artifact rows remain consistent.

---

### AUD-07 — P1 — HTTP rate limits count requests, not JSON-RPC batch messages

**Status:** fixed — the HTTP token and job-submit limiters charge every JSON-RPC message in a batch (`checkMany`), so `tools/call` batches cannot multiply effective limits. Regression test: `mcp/tests/audit-fixes.test.mjs` (AUD-07).

**Location:** `mcp/src/transport/http.ts:341-370` (`tokenLimiter.check(claims.token_id)` once per HTTP request); `mcp/src/transport/http.ts:427-459` (`jobLimiter.check(...)` once per HTTP request); `mcp/src/transport/http.ts:213-228` (`extractJobSubmitRequest()` returns only the first job-submit message in a batch).

**What happens:** the Streamable HTTP transport accepts JSON-RPC batches (up to 100 messages; SDK enforces the 100-message cap). The token rate limiter and job-submit limiter are charged once per HTTP request, not per `tools/call` message. A token with a 120/min limit can execute up to 100 tool calls per request and multiple requests per minute; job-submit calls in a batch are also charged once.

**Repro:** `probe_http_batch_ratelimit2.mjs` starts HTTP with `MOON_WARC_HTTP_RATE_LIMIT_RPM=120`, sends two POSTs each containing 100 `tools/list` JSON-RPC messages:

```text
BATCH 0 STATUS 200 RESPONSES 100
BATCH 1 STATUS 200 RESPONSES 100
TOTAL_TOOL_CALLS 200 RATE_LIMIT_RPM 120
```

**Impact:** budget not enforced causing DoS: an authenticated agent can multiply its effective request/tool rate by up to 100x, bypassing `RATE_LIMIT_RPM` and `JOB_SUBMIT_RPM` (concurrency caps still limit simultaneous jobs, but cheap read tools and job submissions are not rate-limited as documented).

**Fix:** charge the token limiter per `tools/call` message (or per batch message) and charge the job limiter for every job-submit message in a batch; alternatively reject batches containing more than one mutating/job-submit call or cap batch size to 1 for tool calls. Add a batch rate-limit test.

---

### AUD-08 — P1 — Unauthenticated HTTP requests are not rate-limited; auth failures write unbounded audit rows

**Status:** fixed — a per-client-address pre-auth limiter bounds authentication failures, returns `429` with `Retry-After`, and only audits failures within the limit. Regression test: `mcp/tests/audit-fixes.test.mjs` (AUD-08).

**Location:** `mcp/src/transport/http.ts:312-339` (`verifyBearerToken()` runs before `tokenLimiter` at `341`; every failure calls `writeAudit()` at `320-327`); `mcp/src/transport/http.ts:341-370` (limiter only after successful auth).

**What happens:** there is no pre-authentication rate limiter. Every request with a missing/invalid/expired/revoked token performs a SQLite token lookup and, on failure, inserts an `audit_events` row (tenant `"unknown"`). An unauthenticated attacker can flood the endpoint, growing the audit table/WAL without bound (90-day retention only) and consuming SQLite write/CPU resources.

**Repro:** `probe_http.mjs` starts HTTP with a valid bootstrap token and sends 150 POSTs with an invalid bearer token:

```text
STATUSES { '401': 150 }
UNKNOWN_TENANT_AUDIT_ROWS 150 sample authenticate denied E_UNAUTHENTICATED
```

**Impact:** budget not enforced causing DoS (disk/DB fill, SQLite write amplification) from unauthenticated traffic; T7/T12 rate-limit controls are not applied before auth.

**Fix:** add a pre-auth limiter keyed by remote address (and/or a global limiter) before `verifyBearerToken()`; cap or aggregate auth-failure audit writes (e.g., per-IP bucket, sampled audit, or a bounded failure counter) while still auditing authentication failures; return `429` with `Retry-After` when exceeded.

---

### AUD-09 — P1 — SSRF IP classification misses IPv6 transition/site-local ranges and 192.88.99.0/24

**Status:** fixed — the SSRF classifier now blocks IPv4-mapped/compatible, NAT64, 6to4, Teredo, site-local, documentation, benchmarking, ORCHID, discard, multicast, and `192.88.99.0/24` ranges. Regression test: `mcp/tests/audit-fixes.test.mjs` (AUD-09).

**Location:** `mcp/src/archive.ts:274-317` (`classifyIpv4` / `classifyIp`).

**What happens:** `classifyIp()` blocks loopback, RFC1918, link-local, CGNAT, ULA, multicast, unspecified, documentation, and IPv4-mapped addresses, but returns `null` (public/allowed) for:
- IPv6 NAT64 `64:ff9b::/96` (e.g., `https://[64:ff9b::7f00:1]/` or `64:ff9b::a9fe:a9fe` on NAT64 networks),
- IPv6 6to4 `2002::/16`,
- IPv6 Teredo `2001::/32`,
- IPv6 site-local `fec0::/10`,
- IPv6 IPv4-compatible `::/96` (e.g., `::127.0.0.1` normalizes to `[::7f00:1]`; `classifyIp` does not match it),
- IPv4 `192.88.99.0/24` (6to4 relay anycast).

`new URL("https://[64:ff9b::7f00:1]/").hostname` is `[64:ff9b::7f00:1]`; `net.isIP("64:ff9b::7f00:1")` is 6; `classifyIp` falls through to `return null`. `::127.0.0.1` normalizes to `[::7f00:1]` and also falls through.

**Repro:** code inspection plus Node URL normalization check:

```text
::127.0.0.1 isIP 6 urlHost [::7f00:1]
64:ff9b::7f00:1 isIP 6 urlHost [64:ff9b::7f00:1]
2002:7f00:1:: isIP 6 urlHost [2002:7f00:1::]
2001:0:4136:e378:8000:63bf:3fff:fdd2 isIP 6 urlHost [2001:0:4136:e378:8000:63bf:3fff:fdd2]
fec0::1 isIP 6 urlHost [fec0::1]
```

No runtime SSRF probe was possible without a NAT64/6to4/Teredo network; the classification gap is deterministic from the code.

**Impact:** SSRF guard bypass on IPv6 transition networks (NAT64 can map to internal IPv4 services; 6to4/Teredo can reach internal IPv6/IPv4); violates T2 SSRF controls. Requires an HTTPS target and a network with the relevant transition mechanism, so classified P1 rather than P0.

**Fix:** classify all non-global-unicast ranges explicitly (or use a vetted IP-range library): IPv4 `192.88.99.0/24`; IPv6 `::/96` (IPv4-compatible), `::ffff:0:0/96`, `64:ff9b::/96`, `64:ff9b:1::/48`, `100::/64`, `2001::/32`, `2001:2::/48`, `2001:10::/28`, `2001:20::/28`, `2001:db8::/32`, `2002::/16`, `3fff::/20`, `5f00::/16`, `fc00::/7`, `fe80::/10`, `fec0::/10`, `ff00::/8`; add tests for each.

---

### AUD-10 — P1 — `analyze_corpus_quality` archive source silently caps extraction at 100,000 documents

**Location:** `mcp/src/services/corpus.ts:882` (`const maxDocs = Math.min(input.max_documents ?? 100000, 100000);`); schema `mcp/src/tools/schemas.ts:175` allows `max_documents` up to `1,000,000`.

**What happens:** when `analyze_corpus_quality` uses `archive_id`, the service extracts at most 100,000 documents regardless of the requested `max_documents` (up to 1,000,000). The quality report then reports metrics over the truncated 100k corpus, with no warning or error. Artifact-source quality analysis passes the requested `max_documents` to the CLI (up to 1M), so the two source modes behave differently.

**Repro:** code inspection; request `analyze_corpus_quality({ archive_id, max_documents: 1_000_000 })` on an archive with >100k matching documents: `adapter.extract` receives `maxDocs: 100000`, `extraction.kept` is 100000, `documents` is 100000, no warning. (No 100k-document fixture was generated for this audit.)

**Impact:** data silently dropped / wrong verification result: the caller asks for up to 1M documents and receives metrics for only 100k without any indication; violates the tool contract and P1 "data silently dropped".

**Fix:** pass the requested cap (up to the schema/CLI maximum) to `adapter.extract`; if the CLI extract path is intentionally limited to 100k, lower the schema maximum for archive-source quality to 100k and/or reject `max_documents > 100000` with `E_INVALID_ARGUMENT`/`E_LIMIT_EXCEEDED` and document it. Add a test with a >100k fixture or a mocked adapter asserting the requested cap is forwarded.

---

### AUD-11 — P1 — Sync validate lease expires after 90 s with no heartbeat; reaper marks interrupted, then completion overwrites to succeeded

**Status:** fixed — sync validate heartbeats its lease and completion/failure are conditional on state, attempt, and lease owner, so an expired/reaped lease is never overwritten. Regression test: `mcp/tests/audit-fixes.test.mjs` (AUD-11).

**Location:** `mcp/src/services/jobs.ts:611-671` (`startSync` sets a 90 s lease and `lease_owner = "sync-worker"`; `completeSync` updates unconditionally); `mcp/src/services/archive.ts:635-743` (`executeValidate` never heartbeats).

**What happens:** synchronous `validate_archive` uses `startSync()` with a 90 s lease but no heartbeat. If validation runs longer than 90 s, the reaper's `reapExpiredLeases()` marks the job `interrupted` and clears the lease. When validation later finishes, `completeSync()` unconditionally sets `state = 'succeeded'`, overwriting the interrupted state. A client that observed `interrupted` may have resumed/retried; the job state flips back to `succeeded`.

**Repro:** `probe_sync_lease.mjs` uses an injected clock, delays `adapter.validate` 400 ms, advances the clock by 120 s, calls `jobs.reap()`:

```text
RUNNING job_06DQDPN802CSYVS1HFZ8DAZJP0 sync-worker 2026-01-01T00:01:30.000Z
REAP { interrupted: 1, expired_artifacts: 0 }
AFTER_REAP interrupted lease_owner null
VALIDATE_RESULT completed job_06DQDPN802CSYVS1HFZ8DAZJP0
AFTER_COMPLETE succeeded lease_owner null
```

**Impact:** broken job lease/state contract; `get_job_status` can show `interrupted` then `succeeded`; resume/retry semantics are inconsistent; if report storage is enabled, duplicate report artifacts can be created across attempts.

**Fix:** heartbeat the sync validate lease (same 15 s interval as worker jobs) or route sync validate through the worker lease path; make `completeSync`/`failSync` conditional on `state = 'running'`, `attempt`, and `lease_owner`; if the lease was lost, discard the result/artifact and leave the job `interrupted`.

---

### AUD-12 — P2 — `validate_archive` report artifact is orphaned if `completeSync` fails

**Status (2026-12-25): Fixed.** services/archive.ts tracks the report artifact and deletes it when completeSync fails; test in mcp/tests/aud-p2.test.mjs.

**Location:** `mcp/src/services/archive.ts:686-742` (artifact `put` at `709-726`, then `completeSync` at `731-742`); catch at `744-759` calls `failSync` but does not delete the artifact.

**What happens:** with `store_report: true`, the report artifact is committed before `completeSync()`. If `completeSync()` (or `setIdempotencyResponse`) throws, the catch marks the job failed but leaves the report artifact row/file committed (`partial = 0`), orphaned from any succeeded job.

**Repro:** code inspection; monkey-patch `jobs.completeSync` to throw after `artifacts.put` and call `validate_archive({ store_report: true })`; job becomes `failed`, artifact row remains with `deleted_at IS NULL`.

**Fix:** track the report artifact ID and delete it in the catch path if the job did not commit; or mark it `partial = 1` until the job completion transaction commits, then promote it; or commit artifact + job result in one transaction.

---

### AUD-13 — P2 — `workerLoop` has no error boundary; exceptions in `runJob` catch become unhandled rejections

**Status (2026-12-25): Fixed.** workerLoop and runJob cleanup wrapped in error boundaries; audit and cleanup failures are logged and bounded; test in aud-p2.test.mjs.

**Location:** `mcp/src/services/jobs.ts:181-183` (`void this.workerLoop().finally(...)`); `mcp/src/services/jobs.ts:403-438` (catch block calls `writeAudit`, `failJobLease`, `markCancelled` without a surrounding try); `mcp/src/index.ts:250-256` (`unhandledRejection` logs and `process.exit(1)`).

**What happens:** if an error is thrown inside `runJob`'s catch block (e.g., `writeAudit` fails on `fail_job`, `failJobLease` throws, `markCancelled` throws), the rejection propagates out of `workerLoop()`; because the loop is started with `void ...finally()`, it becomes an unhandled rejection and the process exits. The same applies if `claimJob` throws in `workerLoop`.

**Repro:** code inspection; monkey-patch `store.insertAudit` to throw for `action === "fail_job"` while an executor fails; `runJob` catch throws, `workerLoop` rejects, `unhandledRejection` handler exits the server.

**Fix:** wrap `workerLoop` body and `runJob` catch-block cleanup in try/catch; log audit/cleanup failures and continue; never let cleanup/audit errors escape the worker loop.

---

### AUD-14 — P2 — Archive delete never decrements blob refcount; orphan blob GC never runs; tenant quota not freed

**Status (2026-12-25): Fixed.** archive.delete decrements blobs.refcount, restore increments it, tenantUsageBytes excludes refcount=0 blobs, reaper GC verified; test in aud-p2.test.mjs.

**Location:** `mcp/src/services/archive.ts:779-805` (`delete` only calls `softDeleteArchive`); `mcp/src/store/sqlite.ts:604-610` (`upsertBlob` increments refcount); `mcp/src/store/sqlite.ts:1236-1247` (`listOrphanBlobs` requires `refcount <= 0`); `mcp/src/services/jobs.ts:961-965` (reaper GC); contract `docs/mcp/job-artifact-model.md:377` ("when an archive is deleted (soft delete + purge) its `blobs.refcount` is decremented; blobs with `refcount = 0` ... removed after 24 h"); `sqlite.ts:402-410` (`tenantUsageBytes` sums all blobs).

**What happens:** there is no code path that decrements `blobs.refcount` (grep shows only `upsertBlob` increment and `ensureBlobRow` insert). `archive.delete` soft-deletes the archive row but leaves the blob row and file. `listOrphanBlobs` therefore never selects the blob; the reaper never removes it; `tenantUsageBytes` continues to include the blob size, so deleting archives does not free tenant quota. The restore path (`archive.ts:230-300`) also does not increment refcount when the blob already exists.

**Repro:** `probe1.mjs` registers an archive, calls `archive.delete`, then checks `listOrphanBlobs(now+1d)` and the blob file:

```text
DELETE_ARCHIVE arc_... orphan_blobs_after_delete 0
DELETED_ARCHIVE_BLOB_STILL_EXISTS true
```

**Impact:** resource/quota leak and contract violation; repeated register/delete of large archives can exhaust tenant quota even with no active archives. `archive.delete` is not exposed as an MCP tool in v0.9, so this is latent/internal rather than remotely reachable today.

**Fix:** decrement `blobs.refcount` on archive delete/purge (and increment on restore when the blob already exists); compute orphan eligibility from archive references as a fallback; ensure the reaper deletes blob rows/files after the 24 h grace period; add a test that delete frees tenant usage and GC removes the blob.

---

### AUD-15 — P2 — Path jail TOCTOU; `openRegularFile` does not use `O_NOFOLLOW` despite docs claim

**Status (2026-12-25): Fixed.** openRegularFile opens with O_NOFOLLOW|O_CLOEXEC and fstat verification; mcp/README.md aligned; test in aud-p2.test.mjs.

**Location:** `mcp/src/archive.ts:67-122` (`resolveJailedPath` does `realpath` + `stat`; `openRegularFile` uses `open(resolvedPath, "r")` and only `fstat().isFile()`); `mcp/src/archive.ts:145-211` (`detectFormatFromFile` and `hashAndCopyFile` reopen by path); `mcp/README.md:305` claims "files are opened with `O_NOFOLLOW`-style checks and `fstat` verification to avoid TOCTOU and special files"; `docs/mcp/threat-model.md:107-116` claims fd recheck.

**What happens:** after `resolveJailedPath()` returns a canonical path inside a root, `detectFormatFromFile()` opens it, closes it, and `hashAndCopyFile()` opens it again. `openRegularFile()` uses `open(path, "r")` without `O_NOFOLLOW` and does not verify the opened fd is still inside the configured root. A local attacker with write access to a configured root directory can swap the path to a symlink between `realpath` and `open`, causing the server to read a file outside the root into the managed blob store. The docs claim O_NOFOLLOW/TOCTOU protection that is not implemented.

**Repro:** code inspection; no race probe was run (requires write access to a root directory and timing). Minimal test: create a root dir, resolve a file, replace it with a symlink to `/etc/hostname` before `hashAndCopyFile` opens it; the copy succeeds with the outside file's bytes.

**Impact:** defense-in-depth path-jail gap and documentation mismatch; local write access to a root is required, and local same-OS-user processes already have residual filesystem access, so classified P2.

**Fix:** open once with `O_NOFOLLOW` (and `O_CLOEXEC`), `fstat` regular file, verify fd containment (e.g., `openat2` with `RESOLVE_BENEATH`/`RESOLVE_NO_SYMLINKS`, or compare `/proc/self/fd/<fd>` realpath against roots), and stream detect+hash+copy from that same fd. Update `mcp/README.md`/threat model if platform limitations prevent O_NOFOLLOW.

---

### AUD-16 — P2 — `artifacts.put` follows symlinks inside tmpRoot and hashes/copies in separate opens

**Status (2026-12-25): Fixed.** put reports realpath containment, opens source O_NOFOLLOW, and hashes+copies from one descriptor; test in aud-p2.test.mjs.

**Location:** `mcp/src/services/artifacts.ts:30-56` (`copyFileWithFsync` opens source by path); `mcp/src/services/artifacts.ts:128-177` (`put` checks `path.relative(tmpRoot, path.resolve(source_path))`, then `hashFile(source_path)` and `copyFileWithFsync(source_path)` separately); `mcp/src/archive.ts:213-241` (`hashFile` uses `openRegularFile` without O_NOFOLLOW).

**What happens:** `source_path` is checked lexically against `tmpRoot`, but symlinks are followed. A symlink inside `tmpRoot` pointing outside is accepted; `hashFile` and `copyFileWithFsync` read the outside file and commit it as an artifact. Hash and copy are separate opens, so a file changed between them produces a row whose SHA-256 does not match the copied bytes (later reads fail `E_ARTIFACT_CORRUPT`).

**Repro:** `probe_artifact_symlink.mjs` creates `tmp/link.json -> /etc/hostname` and calls `artifacts.put`:

```text
SYMLINK_ARTIFACT art_06HASQ4EKXH8AP3BQ88CQV5R4W size 13 data "4cd71187fc67\n" hostname "4cd71187fc67\n"
```

**Impact:** local file read/TOCTOU if an attacker can write into the server-managed tmp directory (same OS user or a compromised CLI child); source paths are server-generated today, so P2.

**Fix:** open the source with `O_NOFOLLOW`, `fstat` regular file, verify the resolved path is inside `tmpRoot`, and hash+copy from the same fd while enforcing `maxArtifactBytes`; reject symlinks explicitly.

---

### AUD-17 — P2 — `artifacts.put` quota check races with concurrent puts

**Status (2026-12-25): Fixed.** quota is re-checked inside the BEGIN IMMEDIATE artifact commit transaction; test in aud-p2.test.mjs.

**Location:** `mcp/src/services/artifacts.ts:152-157` (`assertQuota` before copy/insert); `mcp/src/services/helpers.ts:14-50` (reads usage then compares).

**What happens:** quota is checked before copying and before the SQLite insert, outside a transaction. Two concurrent `artifacts.put` calls can both observe usage below quota and both commit, exceeding tenant/agent quota.

**Repro:** code inspection; two concurrent puts with a quota just above one artifact's size can both succeed. (No runtime probe run.)

**Fix:** perform quota check + artifact row insert in one `BEGIN IMMEDIATE` transaction, or reserve bytes before copy and recheck/release on failure; include pending reservations in usage.

---

### AUD-18 — P2 — `artifacts.list` and `get_job_status` include expired artifacts until the reaper runs

**Status (2026-12-25): Fixed.** listArtifacts/listArtifactsByJob filter expires_at > now; test in aud-p2.test.mjs.

**Location:** `mcp/src/services/artifacts.ts:273-289` (`list` calls `store.listArtifacts`); `mcp/src/store/sqlite.ts:838-874` (`listArtifacts` filters `deleted_at IS NULL` but not `expires_at`); `mcp/src/services/jobs.ts:729-733` (`toStatus` lists artifacts by job, also only `deleted_at IS NULL`).

**What happens:** an artifact whose `expires_at <= now` is still returned by `artifacts.list` and `get_job_status` until the reaper marks it deleted (reaper runs every 30 s in `engine.ts:127-139`). `artifacts.stat`/`loadArtifact` already returns `E_ARTIFACT_EXPIRED` for the same artifact.

**Repro:** `probe_artifacts.mjs` creates an ephemeral artifact at `2026-01-01T00:00:00Z`, advances the injected clock to `2026-01-03T00:00:00Z`, then calls `artifacts.list` and `artifacts.stat`:

```text
LIST_AFTER_EXPIRY [
  { id: 'art_06HASQ16JTWYZBF0DCC5QZZHYW', expires_at: '2026-01-02T00:00:00.000Z', deleted_at: null }
]
STAT_AFTER_EXPIRY E_ARTIFACT_EXPIRED
```

**Impact:** inconsistent read behavior; callers can see artifact refs that cannot be read. P2 edge case.

**Fix:** filter `expires_at IS NULL OR expires_at > :now` in list/job-status queries (or mark expired rows deleted on read); pass the current clock into the query.

---

### AUD-19 — P2 — `artifacts.open`/`verify` read the entire artifact into memory

**Status (2026-12-25): Fixed.** open streams and hashes chunks while retaining only max_bytes; verify uses streaming hashFile; test in aud-p2.test.mjs.

**Location:** `mcp/src/services/artifacts.ts:227-259` (`open` calls `readFile(filePath)` then truncates to `max_bytes`); `mcp/src/services/artifacts.ts:349-371` (`verify` calls `readFile(filePath)`).

**What happens:** `max_bytes` only truncates after the full file is read; `maxArtifactBytes` defaults to 1 GiB. A 1 GiB artifact read with `max_bytes: 1` still allocates 1 GiB in the server process. `verify` similarly loads the full file.

**Repro:** code inspection; no runtime probe (would require a large artifact). `artifacts.open`/`verify` are internal services, not exposed as MCP tools in v0.9.

**Fix:** stream/hash in chunks; for `open`, read only the requested prefix plus verify the full file via streaming hash; for `verify`, use `hashFile()` streaming.

---

### AUD-20 — P2 — `claimJob` concurrency counts only `running`, not `cancelling`

**Status (2026-12-25): Fixed.** claimJob subqueries count running and cancelling; test in aud-p2.test.mjs.

**Location:** `mcp/src/store/sqlite.ts:1021-1071` (`claimJob` subqueries count `r.state = 'running'`); `mcp/src/services/jobs.ts:535-556` (`submit` counts `queued`, `running`, `cancelling`).

**What happens:** submit-time concurrency counts `queued`, `running`, and `cancelling`, but worker claim-time concurrency counts only `running`. If a job is `cancelling` while another is `running`, a queued job can be claimed, producing more active jobs than the per-agent/tenant cap.

**Repro:** code inspection; scenario: agent has 1 running + 1 cancelling job and 1 queued job; `claimJob` sees only 1 running (< 2) and claims the queued job, yielding 2 running + 1 cancelling = 3 active.

**Fix:** count `state IN ('running', 'cancelling')` in `claimJob` (or use the same active-state definition as `countActiveJobs`).

---

### AUD-21 — P2 — `cancel_job` (queued/interrupted) and `resume_job` do not delete partial artifacts

**Status (2026-12-25): Fixed.** cancel and resume purge partial artifacts for the job; test in aud-p2.test.mjs.

**Location:** `mcp/src/services/jobs.ts:806-825` (queued/interrupted cancel only updates job state); `mcp/src/services/jobs.ts:871-925` (`resume` only updates job state/checkpoint); contract `docs/mcp/job-artifact-model.md:239-241` ("partial artifacts are marked `partial = 1` and deleted on failure/cancel/resume").

**What happens:** no executor currently sets `partial: true` (`grep partial` shows only `artifacts.put` and GC), so this is latent; if a future executor creates partial artifacts, cancelling a queued/interrupted job or resuming a failed/cancelled job leaves them until GC.

**Repro:** code inspection; no runtime probe because no current executor creates partial artifacts.

**Fix:** on cancel/resume, delete `artifacts` rows with `job_id = ? AND partial = 1` (and their files/sidecars), or immediately invoke the partial-artifact GC for that job.

---

### AUD-22 — P2 — `reap` never transitions old `interrupted` jobs to failed/purges them

**Status (2026-12-25): Fixed.** reaper expires interrupted jobs past 30 days as failed E_BUDGET_EXCEEDED and purges them per job-artifact-model 3.8; test in aud-p2.test.mjs.

**Location:** `mcp/src/services/jobs.ts:939-968` (`reap`); `mcp/src/store/sqlite.ts:1184-1192` (`listTerminalJobsBefore` only selects `succeeded`, `failed`, `cancelled`).

**What happens:** jobs marked `interrupted` by lease expiry are resumable and never become terminal; `listTerminalJobsBefore` excludes them, so they are never purged after 30 days. They remain in `jobs`/`job_attempts` indefinitely.

**Repro:** code inspection; mark a job interrupted with `finished_at`/`updated_at` older than 30 days; `reap` does not delete or fail it.

**Fix:** define retention for `interrupted` jobs (e.g., mark failed after 30 days or purge after the retention window) and include them in the reaper; document the policy.

---

### AUD-23 — P2 — `runJob` uses `config.scopes` for cleanup; missing `write` leaves artifacts on cancel/failure

**Status (2026-12-25): Fixed.** internal cleanup context adds write/admin and cleanup failures log at warn; test in aud-p2.test.mjs.

**Location:** `mcp/src/services/jobs.ts:250-257` (`ctx.scopes = [...this.config.scopes]`); `mcp/src/services/jobs.ts:469-488` (`deleteArtifacts` calls `artifacts.delete`); `mcp/src/services/artifacts.ts:291-303` (`delete` requires `write`).

**What happens:** `artifacts.put` does not require `write`, so a worker can create artifacts even when `MOON_WARC_SCOPES` omits `write`; but cleanup calls `artifacts.delete`, which requires `write` and throws `E_FORBIDDEN`. `deleteArtifactRecord` catches and logs at debug, so cancelled/failed jobs leave artifacts behind.

**Repro:** code inspection; configure `MOON_WARC_SCOPES=read,run`, run an `extract_content` job, cancel it; cleanup fails with `E_FORBIDDEN` and the artifact remains.

**Fix:** use an internal cleanup context with `write`/`admin` for job-owned artifact deletion, or add an internal `deleteArtifactForJob` that does not depend on the server's configured scopes; ensure cleanup failures are visible.

---

### AUD-24 — P2 — `validate_archive` handler calls `archive.get` after job acceptance; error provenance lacks `job_id`

**Status (2026-12-25): Fixed.** accepted/completed provenance tolerates a deleted archive; error extras include job_id; test in aud-p2.test.mjs.

**Location:** `mcp/src/tools/registry.ts:254-318` (`validateHandler`; accepted path calls `engine.archive.get` at `262`; error path extras only `archiveExtras(args.archive_id)` at `314`).

**What happens:** if the archive is deleted between `engine.archive.validate()` returning `accepted` and `engine.archive.get()`, the handler returns an error envelope even though a job was accepted. On errors after job creation (e.g., CLI failure), the error envelope's provenance lacks `job_id` even though `error.details.job_id` is present.

**Repro:** code inspection; delete archive concurrently after validate submit; accepted job exists but handler returns `E_NOT_FOUND`; error envelope provenance has no `job_id`.

**Fix:** include archive metadata in the validate submission result (or tolerate a deleted archive for the accepted envelope); add `jobId` to error extras when `error.details.job_id` is present.

---

### AUD-25 — P2 — `validateEnvelope`/`toCallToolResult` can emit an invalid error envelope when provenance is invalid

**Status (2026-12-25): Fixed.** toCallToolResult validates and falls back to a schema-valid provenance; test in aud-p2.test.mjs.

**Location:** `mcp/src/tools/envelope.ts:316-397` (`validateEnvelope` checks provenance; `toCallToolResult` builds an error envelope with `provenance: provenance as Provenance` without re-validating).

**What happens:** if a handler returns an envelope whose provenance fails `provenanceSchema`, `validateEnvelope` reports issues, but `toCallToolResult` constructs the fallback error envelope using the same invalid/undefined provenance. The returned `structuredContent` can violate the error-envelope schema.

**Repro:** code inspection; pass an envelope with `provenance: undefined` to `toCallToolResult`; fallback error envelope has `provenance: undefined`.

**Fix:** construct a minimal valid fallback provenance (or validate the fallback error envelope) before returning; never return an envelope that fails self-validation.

---

### AUD-26 — P2 — `trimQualityExamples` truncates without setting a truncation flag

**Status (2026-12-25): Fixed.** examples_truncated/domains_truncated/warnings_truncated optional fields added to QualityReport and docs, set on inline trim; test in aud-p2.test.mjs.

**Location:** `mcp/src/tools/envelope.ts:209-226`; contract `docs/mcp/tools.md:1997-2001` ("List/preview fields are truncated at their documented boundary and a `truncated`/`*_truncated` flag is set").

**What happens:** when `analyze_corpus_quality` exceeds `MAX_INLINE_BYTES`, `trimQualityExamples` halves `examples`, `domains`, or `warnings` but does not set any truncation flag; `qualityReportSchema` has no such flag. Callers cannot tell the list was truncated.

**Repro:** code inspection; construct a quality result >256 KiB with many examples/domains/warnings; `fitEnvelopeToInlineLimit` halves them silently.

**Fix:** add documented flags (e.g., `examples_truncated`, `domains_truncated`, `warnings_truncated`) to the result schema and set them when trimming; or trim at the service boundary with the flag.

---

### AUD-27 — P2 — `trimSnapshotBody`/`trimCompareDiff` slice UTF-16 code units and can split surrogate pairs

**Status (2026-12-25): Fixed.** truncation operates on UTF-8 code point boundaries and reports byte-accurate counts; test in aud-p2.test.mjs.

**Location:** `mcp/src/tools/envelope.ts:150-185` (`trimSnapshotBody` uses `body.data.slice(0, nextLength)`; `trimCompareDiff` uses `body.diff.slice(0, nextLength)`).

**What happens:** slicing a JS string by code units can split a surrogate pair, leaving a lone surrogate in `data`/`diff`; `body.bytes = Buffer.byteLength(nextData, "utf8")` then counts the replacement encoding, which may not match the actual truncated byte prefix.

**Repro:** code inspection; a body containing an emoji at the truncation boundary produces a lone surrogate and a `bytes` value that does not correspond to the original UTF-8 prefix.

**Fix:** truncate at UTF-8/code-point boundaries (operate on `Buffer`/`TextEncoder` or iterate code points) and compute `bytes` from the actual prefix.

---

### AUD-28 — P2 — Empty `url` selector accepted; `get_snapshot` with `url: ""` selects the `warcinfo` record

**Status (2026-12-25): Fixed.** url selectors require minLength 1 in schemas/service and docs; test in aud-p2.test.mjs.

**Location:** `mcp/src/tools/schemas.ts:85` (`searchInputSchema.url` no minLength), `:104` (`getSnapshotInputSchema.url` no minLength), `:116` (`selectorSchema.url` no minLength); `mcp/src/services/replay.ts:394-413` (`resolveSnapshot` treats `url !== undefined` as a URL selector; `computeSurt("")` returns null; `findSnapshotByUrl` matches `url = ""`).

**What happens:** `url: ""` is accepted by the schemas. `get_snapshot({ archive_id, url: "" })` resolves the `warcinfo` record (which has an empty target URI) and returns its body; `search_snapshots({ archive_id, url: "" })` similarly matches empty-URL records. The CLI rejects `--url ""`, but the MCP service resolves it via `snapshot_id` before calling the CLI.

**Repro:** `probe_empty_url.mjs`:

```text
EMPTY_URL_SNAPSHOT {"snapshot_id":"snap_N13H5DKNWDM38TP9SEC01X5RX8","url":"","record_type":"warcinfo","http_status":null,"mime":"application/warc-fields","body":{"bytes":66,"total_bytes":66}}
```

**Impact:** surprising selector behavior; empty URL should be invalid. P2 edge case.

**Fix:** add `.min(1)` to `url` in `searchInputSchema`, `getSnapshotInputSchema`, and `selectorSchema`; reject empty URL with `E_INVALID_ARGUMENT`.

---

### AUD-29 — P2 — `runDedupJob` reads the full dedup report into memory and re-serializes it

**Status (2026-12-25): Fixed.** dedup report artifact is streamed with a merged header instead of parse/re-serialize; summary uses bounded CLI output.

**Location:** `mcp/src/services/corpus.ts:1029-1077` (`JSON.parse(await readFile(reportPath, "utf8"))`, then `JSON.stringify(reportContent, null, 2)`).

**What happens:** the CLI dedup report contains the full cluster/mapping data; the service reads the entire report into memory, spreads it into `reportContent`, and writes it again. For a large corpus (up to 100k documents from `extract_content`), this can spike server memory and duplicate the report in memory.

**Repro:** code inspection; no runtime probe. `reportPath` is generated by the CLI and can be large for many duplicates.

**Fix:** stream/copy the report file into the artifact instead of parsing/re-serializing the full report; parse only the summary fields needed for the result (or cap report size); write the final report incrementally.

---

### AUD-30 — P2 — CLI `extract`/`index`/`snapshot`/`export` load all records (and sometimes full output) into memory

**Status (2026-12-25): Fixed.** extract streams WARC records via scan_warc_stream; remaining bounded in-memory working sets documented as accepted residual risk in threat-model.md.

**Location:** `cmd/moon-warc/commands.mbt:421-451` (`load_records_with_filenames` pushes every record into an array); `cmd/moon-warc/extract.mbt:341-434` (`all_docs`/`kept_docs` arrays + full JSONL string + gzip buffer); `cmd/moon-warc/export.mbt:250-348` (`lines` array + full part bytes); `cmd/moon-warc/snapshot.mbt:661-692` (`load_records`); `cmd/moon-warc/archive.mbt:198-239` (`load_wacz` reads the whole WACZ file and all records).

**What happens:** these CLI paths materialize all WARC records and/or all output in memory before writing. A large archive (up to `MAX_ARCHIVE_BYTES` 2 GiB) or a large `max_documents`/`max_chars` request can exhaust the CLI child's memory; the Node server survives (child process), but the host can be under memory pressure. Related to D3/D4 (decompression/record budgets) and the accepted residual risk that CLI child memory is not hard-limited.

**Repro:** code inspection; no 2 GiB fixture run. `load_records` is used by `extract`, `index`, and `snapshot`; `export` loads all corpus records and builds all lines.

**Fix:** stream WARC records and write JSONL/parts incrementally; enforce `MAX_RECORDS`/`MAX_DECOMPRESSED_BYTES` during streaming; avoid building full output strings/gzip buffers in memory.

---

### AUD-31 — P2 — CLI `reject()` omits `--mime`, `--status-min`, `--status-max`; non-extract commands silently accept them

**Status (2026-12-25): Fixed.** verified reject includes mime/status-min/status-max and extract allows them at main 992235d; CLI test added in aud-p2.test.mjs.

**Location:** `cmd/moon-warc/main.mbt:50-188` (`reject` never pushes `mime`, `status_min`, `status_max`); `cmd/moon-warc/main.mbt:247-255` (`extract` allowed list omits them); `cmd/moon-warc/args.mbt:177-181` (parser accepts them).

**What happens:** because `reject()` does not include these options, every command accepts `--mime`, `--status-min`, and `--status-max` and silently ignores them. `extract` works with them only because `reject()` is missing them; if `reject()` is fixed without adding them to the extract allowed list, extract would break.

**Repro:** debug CLI:

```text
$ moon-warc inspect docs/sample-cli.warc --mime text/html --json   # exit 0 (should reject)
$ moon-warc validate docs/sample-cli.warc --status-min 200 --json  # exit 0 (should reject)
$ moon-warc extract docs/sample-cli.warc -o /tmp/extract_mime.jsonl --mime text/html --status-min 200 --status-max 299 --json  # exit 0
```

**Impact:** CLI contract/UX bug; typos/unsupported flags are silently accepted; latent breakage if `reject` is fixed. P2.

**Fix:** add `mime`, `status-min`, `status-max` to `reject()` and to the `extract` allowed list; add CLI tests for rejection on non-extract commands and acceptance on extract.

---

### AUD-32 — P2 — CLI error classification maps usage errors to `E_ADAPTER_ERROR`/`E_ARCHIVE_CORRUPT`; CLI stderr can include absolute paths

**Status (2026-12-25): Fixed.** exit-2 usage errors map to E_INVALID_ARGUMENT, corrupt regex narrowed, host paths sanitized; test in aud-p2.test.mjs.

**Location:** `mcp/src/adapter/cli.ts:196-300` (`classifyStderr`/`classifyCliError`); `mcp/src/adapter/cli.ts:545-580` (`runChecked`); `mcp/src/errors.ts:98-111` (`sanitizeMessage` does not strip paths).

**What happens:** `classifyStderr` falls back to `E_ADAPTER_ERROR` for exit-2 usage errors that do not match its regexes (e.g., `validate --strict --compat`, `snapshot --max-body-bytes 0`, `index --format bogus`), and its broad `/warc|gzip|zip|eof|truncat|corrupt|invalid|malformed|parse|manifest|datapackage|cdxj|pages\.jsonl/` regex maps messages containing "invalid" to `E_ARCHIVE_CORRUPT`. CLI stderr often includes absolute paths (e.g., `failed to stat '/nonexistent/foo.warc'`); `classifyStderr` returns that raw message, so MCP error messages can include absolute host paths (contract `application-api.md:65` forbids absolute host paths outside caller roots).

**Repro:** debug CLI and adapter code inspection:

```text
$ moon-warc validate --strict --compat docs/sample-cli.warc --json
error: --strict and --compat are mutually exclusive   # exit 2 -> adapter classifyStderr -> E_ADAPTER_ERROR
$ moon-warc inspect /nonexistent/foo.warc --json
error: failed to stat '/nonexistent/foo.warc': ...    # absolute path in stderr
```

**Impact:** wrong error codes for usage errors; possible host-path disclosure in error messages. P2.

**Fix:** map exit-2 usage errors to `E_INVALID_ARGUMENT`; narrow the corrupt-archive regex; strip/replace absolute paths in CLI stderr before returning messages (or use basename); add error-matrix tests for usage errors and path hygiene.

---

### AUD-33 — P2 — `register_archive` ignores `format_hint`

**Status (2026-12-25): Fixed.** format_hint contradicting magic bytes is rejected with E_UNSUPPORTED_FORMAT; application-api.md updated; test in aud-p2.test.mjs.

**Location:** `mcp/src/services/archive.ts:194-199` (logs debug and ignores mismatch); contract `docs/mcp/application-api.md:410` ("Detect format from magic bytes ... with `format_hint` as a tie-breaker").

**What happens:** `format_hint` is accepted by the schema but never used to influence detection or reject a mismatch; the service only logs a debug message. If magic bytes are ambiguous/unknown, `format_hint` cannot act as a tie-breaker.

**Repro:** code inspection; call `register_archive({ source, format_hint: "wacz" })` on a `.warc` file; result format is `warc`, no error/warning.

**Fix:** use `format_hint` as a tie-breaker when magic bytes are ambiguous, or reject a mismatch with `E_UNSUPPORTED_FORMAT`/`E_INVALID_ARGUMENT` and document the behavior.

---

### AUD-34 — P2 — `search_snapshots` text filter uses SQLite `lower()` (ASCII-only)

**Status (2026-12-25): Fixed.** mw_contains_ci SQLite function provides Unicode-aware case-insensitive substring matching; test in aud-p2.test.mjs.

**Location:** `mcp/src/store/sqlite.ts:224-227` (`instr(lower(url), lower(?)) > 0`).

**What happens:** SQLite's built-in `lower()` only folds ASCII characters; a search for `ä` will not match `Ä` in a URL, and other non-ASCII case variants fail. The contract describes `text` as a URL substring filter without documenting ASCII-only behavior.

**Repro:** code inspection; SQLite `lower('Ä')` returns `'Ä'`. No runtime probe needed.

**Fix:** normalize URLs/search text with a Unicode-aware lowercase in JS and store/query a normalized column, or document ASCII-only semantics and add a test.

---

### AUD-35 — P2 — `search_snapshots` concurrent `ensureIndex` builds duplicate CLI indexes

**Status (2026-12-25): Fixed.** per-archive single-flight index build; test in aud-p2.test.mjs.

**Location:** `mcp/src/services/search.ts:117-168` (`ensureIndex` checks `indexed_at`, then runs `adapter.index` and `replaceSnapshots` with no single-flight lock).

**What happens:** two concurrent `search_snapshots` calls on an unindexed archive both observe `indexed_at === null`, both run the CLI `index` command, and both call `replaceSnapshots`. The last writer wins; work is duplicated and a slower build can overwrite a newer index.

**Repro:** code inspection; no runtime probe. Both calls use distinct `ctx.request_id` tmp dirs, so no temp collision, but duplicate CLI work and write amplification occur.

**Fix:** add a per-archive in-process single-flight lock (or DB advisory lock); after acquiring, re-check `indexed_at`/`indexed_sha256` before running the CLI.

---

### AUD-36 — P2 — Trusted proxy `X-Forwarded-Host` uses the first comma-separated value

**Status (2026-12-25): Fixed.** last proxy-appended X-Forwarded-Host value is used; threat-model.md updated; test in aud-p2.test.mjs.

**Location:** `mcp/src/transport/http.ts:282-287` (`headerValue(req.headers["x-forwarded-host"])` then `.split(",")[0]`).

**What happens:** when `MOON_WARC_HTTP_TRUSTED_PROXY=true`, the server trusts the first comma-separated `X-Forwarded-Host` value. If a proxy appends the original client-supplied header (rather than overwriting it), the client-controlled first value wins the Host allowlist check. `headerValue` also picks the first header if multiple are present.

**Repro:** code inspection; no runtime probe. A proxy that appends (`X-Forwarded-Host: client-value, proxy-value`) would let a client choose the first value.

**Fix:** use the last value (proxy-appended) or require the proxy to overwrite; document the expected proxy behavior; reject multiple conflicting values.

---

### AUD-37 — P2 — `isLoopbackHost` accepts any hostname starting with `127.`

**Status (2026-12-25): Fixed.** only exact localhost, ::1, and IPv4 loopback literals are accepted; test in aud-p2.test.mjs.

**Location:** `mcp/src/transport/http.ts:49-52` (`normalized.startsWith("127.")`); `mcp/src/transport/http.ts:246-251` (bind refusal check).

**What happens:** `MOON_WARC_HTTP_HOST=127.evil.com` (or any hostname beginning `127.`) is treated as loopback, bypassing the refusal to bind non-loopback addresses without `--allow-insecure-bind`. `server.listen()` then resolves the hostname via DNS; if it resolves to a non-loopback address, the server binds it without the warning/refusal.

**Repro:** code inspection; `isLoopbackHost("127.evil.com")` returns true. No DNS fixture was used.

**Fix:** parse exact IP addresses with `net.isIP` and check `127.0.0.0/8`; only accept exact `localhost`, `::1`, and IPv4 loopback literals.

---

### AUD-38 — P2 — `bootstrapToken` returns an existing token row without checking current config

**Status (2026-12-25): Fixed.** explicit identity/scope config is compared and the row rebound; revoked bootstrap tokens error; test in aud-p2.test.mjs.

**Location:** `mcp/src/auth/tokens.ts:124-165` (`bootstrapToken` looks up by hash and returns `existing` without comparing tenant/agent/scopes).

**What happens:** if `MOON_WARC_HTTP_TOKEN` is reused after changing `MOON_WARC_TENANT_ID`, `MOON_WARC_AGENT_ID`, or `MOON_WARC_SCOPES`, `bootstrapToken` returns the old row with the old tenant/agent/scopes. The operator's new config is silently ignored; a token intended to be restricted/rebound keeps its old privileges. A revoked existing token is also returned (server starts with an unusable token).

**Repro:** `probe_bootstrap.mjs`:

```text
FIRST local local ["read","write","run","cancel"]
SECOND_CONFIG acme agent2 read
SECOND_RETURNED local local ["read","write","run","cancel"]
```

**Impact:** config drift/security expectation mismatch; P2.

**Fix:** compare existing row's tenant/agent/scopes with current config; update the row or fail with a clear error; if the existing token is revoked, report it or create a new token; document rotation via `token revoke`/`token create`.

---

### AUD-39 — P2 — Authorization denials for corpus/job tools are not audited

**Status (2026-12-25): Fixed.** extract/quality/dedup/export/job handlers audit E_FORBIDDEN/E_NOT_FOUND with target_type/target_id; test in aud-p2.test.mjs.

**Location:** `mcp/src/tools/registry.ts:491-696` (extract/quality/dedup/export/get_job_status/cancel_job handlers do not call `auditReadDenial`); `mcp/src/services/corpus.ts:314-329` (`preflightArchive`/`preflightCorpusArtifact` throw without audit), `:621-715` (`extractContent`/`analyzeQuality`/`deduplicate`/`exportDataset` preflight before `submitAndRun`); `mcp/src/services/jobs.ts:698-711` (`loadVisibleJob` throws without audit), `:790-800` (`cancel`); contract `docs/mcp/threat-model.md:216,396` ("every authorization denial writes an `audit_events` row").

**What happens:** `inspect_archive`, `search_snapshots`, `get_snapshot`, and `compare_snapshots` call `auditReadDenial`; `validate_archive`/`register_archive` audit errors in their service catch blocks (outcome `"error"`, not `"denied"`). The corpus tools (`extract_content`, `analyze_corpus_quality`, `deduplicate_corpus`, `export_dataset`) and job tools (`get_job_status`, `cancel_job`) throw `E_FORBIDDEN`/`E_NOT_FOUND` for missing scope, private/cross-tenant resources, or foreign jobs without writing any audit row. `compare_snapshots` only audits the left archive (known D-044).

**Repro:** code inspection; call `extract_content` with a token lacking `run` or with another agent's private archive; response is `E_FORBIDDEN`/`E_NOT_FOUND` and no `audit_events` row is inserted. Same for `get_job_status`/`cancel_job` on another agent's job.

**Impact:** audit gap; violates the threat-model requirement that every authorization denial is audited. P2 (no data exposure).

**Fix:** audit every `E_FORBIDDEN`/`E_NOT_FOUND` denial in the handlers/services with the correct `target_type`/`target_id` (`archive`, `artifact`, `job`), `outcome: "denied"`, and `error_code`; include `jobId`/`artifactId` provenance extras where known. Consider changing validate/register denial audit outcome from `"error"` to `"denied"`.

---

### AUD-40 — P2 — `get_snapshot` with `include_body: false` still decodes the full body and enforces `MAX_SNAPSHOT_BODY_BYTES`

**Status (2026-12-25): Fixed.** snapshot_payload_meta skips body decode/limit when --no-body; compare maps limit to MAX_COMPARE_BODY_BYTES; test in aud-p2.test.mjs.

**Location:** `cmd/moon-warc/snapshot.mbt:511-538` (`snapshot_info_from_record` calls `snapshot_payload(prec)` before checking `q.include_body`; raises if `total > MAX_SNAPSHOT_BODY_BYTES`); `cmd/moon-warc/snapshot.mbt:401-450` (`snapshot_payload` decodes `Content-Encoding`); `mcp/src/services/replay.ts:454-478` (`getSnapshot` passes `includeBody: false` and `maxBodyBytes: 1`).

**What happens:** even when `include_body: false` (CLI `--no-body`), the CLI decodes the full HTTP entity body (including gzip/deflate) and rejects bodies whose decoded size exceeds 64 MiB. A valid archive with a large encoded body cannot be inspected with `include_body: false`; the server also spends CPU/memory decoding a body it will not return.

**Repro:** crafted 66,621-byte WARC containing a response with `Content-Encoding: gzip` whose body expands to 68,157,440 bytes:

```text
$ moon-warc snapshot /tmp/big-encoded.warc --url https://example.org/big --no-body --json
{"ok":false,"error":"snapshot body exceeds MAX_SNAPSHOT_BODY_BYTES"}   # exit 1
```

**Impact:** broken `include_body: false` contract for large/corrupt-encoded bodies; unnecessary decode work. P2 edge case.

**Fix:** when `!q.include_body`, skip `snapshot_payload` body decoding and the `MAX_SNAPSHOT_BODY_BYTES` check; return metadata/headers only. Only decode and enforce the limit when `include_body` is true. Also map `compare_snapshots` >64 MiB body errors to `MAX_COMPARE_BODY_BYTES` (currently the CLI error surfaces as `MAX_SNAPSHOT_BODY_BYTES`).

---

### AUD-41 — P2 — Home directory and SQLite DB/WAL/SHM permissions are not enforced

**Status (2026-12-25): Fixed.** home chmod 0700 at startup; SQLite db/wal/shm chmod 0600; test in aud-p2.test.mjs.

**Location:** `mcp/src/store/sqlite.ts:287-305` (`mkdirSync(path.dirname(dbPath), { mode: 0o700 })` only if creating; `DatabaseSync` creates DB with default umask); `mcp/src/engine.ts:87-90`; contract `docs/mcp/job-artifact-model.md:357` ("`MOON_WARC_HOME` ... MUST be ... mode `0700`. Subdirectories are created with `0700`, files with `0600`"); `docs/mcp/threat-model.md:116`.

**What happens:** if `MOON_WARC_HOME` already exists with mode `0755`, the server does not chmod it; SQLite creates `metadata.sqlite3`, `-wal`, and `-shm` with the process umask (observed `0644`). The DB contains token hashes, archive/job/artifact metadata, and audit events. Blobs/artifacts are created `0600` and tenant dirs `0700`, but the DB files are not.

**Repro:** `probe_perms.mjs` pre-creates the home dir with `0755`, starts the engine, registers an archive:

```text
HOME_MODE 755
DB_MODE 644
WAL_MODE 644
SHM_MODE 644
BLOB_MODE 600
TENANT_DIR_MODE 700
```

**Impact:** local OS users other than the server user can read the SQLite DB if the home dir is loose; violates the documented `0700`/`0600` requirement. P2 (local same-user residual risk is already documented; this is a hardening gap).

**Fix:** verify/chmod `MOON_WARC_HOME` to `0700` at startup (fail or warn if not owned by the server user); create/chmod `metadata.sqlite3`, `-wal`, `-shm` to `0600`; ensure all subdirectories/files follow `0700`/`0600`.

---

### AUD-42 — P2 — Token CLI silently ignores unknown flags

**Status (2026-12-25): Fixed.** token subcommand flags are allowlisted and unknown flags exit 2; test in aud-p2.test.mjs.

**Location:** `mcp/src/index.ts:79-101` (`parseTokenArgs` accepts any `--key value`); `mcp/src/index.ts:121-176` (`runTokenCommand` only reads known keys).

**What happens:** `moon-warc-mcp token create --bogus x` succeeds; typos such as `--scope` instead of `--scopes` or `--tenant` instead of `--tenant-id` are silently ignored and defaults are used.

**Repro:** code inspection; `parseTokenArgs` stores unknown keys, `runTokenCommand` ignores them.

**Fix:** validate allowed flags per token subcommand and reject unknown flags with exit code 2.

---

### AUD-43 — P2 — Job wait/cancel and corpus wait use `Date.now()` instead of the injected clock

**Status (2026-12-25): Fixed.** wait/cancel/submitAndRun deadlines use this.clock().

**Location:** `mcp/src/services/jobs.ts:780` (`wait` deadline), `:851` (`cancel` deadline); `mcp/src/services/corpus.ts:549` (`submitAndRun` deadline).

**What happens:** the engine accepts an injected `clock` for tests and timestamps, but wait/cancel deadlines use real `Date.now()`. With a fake clock, waits use real wall time; production behavior is unaffected.

**Repro:** code inspection; no runtime probe.

**Fix:** use `this.clock().getTime()` for deadlines consistently.

---

### AUD-44 — P2 — `markStuckCancelling` does not clear lease fields

**Status (2026-12-25): Fixed.** markStuckCancelling and queued/interrupted cancel clear lease_owner/lease_expires_at; test in aud-p2.test.mjs.

**Location:** `mcp/src/store/sqlite.ts:997-1014` (`markStuckCancelling` updates `state`, `finished_at`, `updated_at` but not `lease_owner`/`lease_expires_at`).

**What happens:** a stuck `cancelling` job becomes `cancelled` but retains the old `lease_owner`/`lease_expires_at`; `resume` sets it `queued` without clearing them, so the row has a stale lease until the next claim overwrites it.

**Repro:** code inspection; no runtime probe.

**Fix:** clear `lease_owner = NULL, lease_expires_at = NULL` in `markStuckCancelling` (and when cancelling queued/interrupted jobs).

---

### AUD-45 — P2 — Generic `updateJob` has no state guard; multi-process races can overwrite terminal states

**Status (2026-12-25): Fixed.** conditional updateJobIfState guards cancel/resume transitions; test in aud-p2.test.mjs.

**Location:** `mcp/src/services/jobs.ts:806-844` (`cancel` running/queued updates), `:902-910` (`resume` update); `mcp/src/store/sqlite.ts:750+` (`updateJob` updates by `job_id` only).

**What happens:** `cancel`/`resume` load a row, then call `updateJob` without a `WHERE state = ...` guard. In a single process the calls are synchronous, but multiple server processes sharing one `MOON_WARC_HOME` (local multi-agent setup) can interleave: e.g., a worker completes a job between another process's load and cancel update, and cancel overwrites `succeeded` with `cancelling`/`cancelled`.

**Repro:** code inspection; no multi-process probe run.

**Fix:** make state transitions conditional (`WHERE job_id = ? AND state = ?` / expected lease/attempt) and check `changes`; return conflict if the transition lost the race.

---

### AUD-46 — P2 — `executeValidate` calls `startSync` outside its try block

**Status (2026-12-25): Fixed.** startSync moved inside the try; conflicts are wrapped with job_id; test in aud-p2.test.mjs.

**Location:** `mcp/src/services/archive.ts:635-636` (`const { attempt } = this.jobs.startSync(...)` before `try {`).

**What happens:** if `startSync` throws (e.g., the job was cancelled between `jobs.submit` and `executeValidate`), the error bypasses the `failSync` catch; the job remains in its current state (cancelled/queued) and the error propagates without a `job_id` wrapper. In a single process the window is small, but concurrent cancel/HTTP requests can hit it.

**Repro:** code inspection; no runtime probe.

**Fix:** move `startSync` inside the try block and handle `E_CONFLICT` by returning the current job state or marking it failed appropriately.

---

### AUD-47 — P2 — URL fetch redirect response bodies are drained without a byte cap

**Status (2026-12-25): Fixed.** redirect responses are destroyed after reading headers; test asserts source.

**Location:** `mcp/src/archive.ts:412-414` (`response.resume()` for 3xx responses).

**What happens:** redirect responses are drained without counting bytes or enforcing `maxUrlFetchBytes`; an attacker-controlled redirect target can stream a large body until the fetch deadline (default 300 s), consuming bandwidth/time. The final 2xx body is capped, but redirect bodies are not.

**Repro:** code inspection; no runtime probe.

**Fix:** cap/destroy redirect response bodies (e.g., read at most a small limit or destroy after reading headers), or count redirect bytes toward `maxUrlFetchBytes`.

---

## 4. Overlaps with known open defects (D1–D12)

These are already tracked in the gate evidence/defects; the audit confirmed them but does not count them as new findings:

- **D1 (P1):** schema validation errors bypass the error envelope/provenance — confirmed by the todo tests G8.4/G12.6; not re-reported.
- **D2 (P1):** idempotent replay provenance inconsistent for job-capable tools — confirmed by G8.3; not re-reported. (AUD-01's same-key concurrent race is a separate data-corruption bug.)
- **D3 (P1):** `MAX_DECOMPRESSED_BYTES` 8 GiB cumulative not implemented — AUD-05 is a distinct corpus-artifact gzip path with no cap at all; fixing D3 should cover both, and AUD-30 (CLI memory) is related.
- **D4 (P2):** `MAX_RECORDS` enforced only for search index records — related to AUD-30 (CLI loads all records); not re-reported.
- **D5 (P2):** `E_LIMIT_EXCEEDED` details shape gaps — related to AUD-32 error mapping; not re-reported.
- **D6 (P2):** `E_VALIDATION_FAILED` details omit `warning_count` — not re-reported.
- **D7 (P2):** orphan artifact directories without DB rows not GC'd — related to AUD-12 (artifact orphan on completeSync failure) and AUD-14 (blob GC); not re-reported.
- **D8 (P2):** structured JSONL logs under `$MOON_WARC_HOME/logs/` not implemented — not re-reported.
- **D9 (P2):** `MAX_RECORD_BYTES`/`MAX_HEADER_BYTES`/`WORKERS` docs mismatch — related to the single worker loop in `jobs.ts:220-242`; not re-reported.
- **D10 (P2):** artifact sidecar deletion not detected — not re-reported.
- **D11 (P2):** `tools.md` per-tool error lists omit `E_RATE_LIMITED` — not re-reported.
- **D12 (P2):** artifact sidecar provenance omits `archive_id` while the artifacts row links it — audit confirmed this also affects `export_dataset` part/manifest sidecars and `deduplicate_corpus`/`analyze_corpus_quality` sidecars (they omit `archive_id`, `archive_sha256`, and/or `artifact_ids`); fixing D12 should cover all artifact sidecars. Not counted as a new finding.
- **D-044 (P2):** `compare_snapshots` denial audit records only `left.archive_id`; `registerToolsOnServer` monkey-patches private `_requestHandlers` — confirmed; not re-reported. AUD-39 covers the broader missing denial-audit gap.

## 5. Notes and non-findings

- `npm ci`/`npm run build` succeeded; the 3 test failures are due to the release CLI not being built in this workspace (tests expect `_build/native/release/.../moon-warc`; only the debug CLI was built). The 17 todo tests correspond to known open defects.
- No `mcp/src` or CLI source files were modified; this report is the only repository change.
- Probe scripts were kept outside the repository under `~/.capy/work/audit/` (`probe_race.mjs`, `probe_race_idem.mjs`, `probe_race_deterministic.mjs`, `probe1.mjs`, `probe2.mjs`, `probe_env.mjs`, `probe_async_validate.mjs`, `probe_sync_lease.mjs`, `probe_audit_failure.mjs`, `probe_artifact_symlink.mjs`, `probe_artifacts.mjs`, `probe_bootstrap.mjs`, `probe_empty_url.mjs`, `probe_http.mjs`, `probe_http_batch.mjs`, `probe_http_batch_ratelimit.mjs`, `probe_http_batch_ratelimit2.mjs`, `probe_perms.mjs`, `fake-moon-warc.sh`). They are not part of the PR.
- The P0 deterministic probe uses a test-only monkey-patch of `fs.promises.rename` to widen the race window; the natural-race probes reproduced the same missing-blob outcome without monkey-patching.
