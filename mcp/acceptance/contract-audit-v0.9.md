# Contract conformance audit — v0.9 MCP server

Date: 2026-12-25  
Audited commit: `1a3662e` (`main`, merge of PR #81); CA-01 – CA-04 fixed in PR #91 and CA-05 – CA-32 fixed in PR #94  
Scope: `docs/mcp/tools.md` and `docs/mcp/application-api.md` (with `job-artifact-model.md` where referenced) versus the actual `tools/list` JSON Schema and runtime behavior of the `moon-warc` MCP server.  
Mode: read-only on `mcp/src`; this report is the only change in the PR. Defects are reported, not fixed.

## 1. Summary

| Severity | Count | IDs |
| --- | ---: | --- |
| P0 | 1 | CA-01 |
| P1 | 3 | CA-02, CA-03, CA-04 |
| P2 | 28 | CA-05 … CA-32 |
| **Total** | **32** | |

All findings below were reproduced against the built server and CLI at `1a3662e` unless marked **static** (code-path verified, not runtime-reproduced). Known/tracked defects D1–D12 and `mcp/acceptance/defects.json` entries are listed separately in §5 and are not re-filed; D11 is explicitly excluded per MOON-113.

**Fix status (2026-12-25):** CA-01, CA-02, CA-03, CA-04 and the Cline `metadata.propertyNames` host blocker are fixed in PR #91 and recorded as D-057–D-061 in `defects.json`; the P2 findings CA-05–CA-32 are fixed in PR #94 and recorded as CA-05–CA-32 in `defects.json`.

### 1.1 Findings index

| ID | Severity | Area | Finding | Evidence | Status |
| --- | --- | --- | --- | --- |
| CA-01 | P0 | security/adapter | CLI child environment leaks `MOON_WARC_HTTP_TOKEN` bearer token | runtime (stdio + HTTP) | fixed |
| CA-02 | P1 | jobs/validate | `validate_archive` with `async:true` or `wait_seconds:0` returns a queued job that never executes and consumes concurrency slots | runtime | fixed |
| CA-03 | P1 | tools/get_job_status | `include_result` / `include_artifacts` ignored when `wait_seconds > 0` | runtime | fixed |
| CA-04 | P1 | corpus/quality | Archive-source `analyze_corpus_quality` silently clamps extraction `max_documents` to 100,000 despite documented 1,000,000 | runtime | fixed |
| CA-05 | P2 | schema/output | `outputSchema` is not the documented envelope schema | runtime (`tools/list`) | fixed |
| CA-06 | P2 | schema/input | Draft-07 `$schema`, all `default` keywords omitted, `anyOf` instead of `oneOf`/type arrays | runtime (`tools/list`) | fixed |
| CA-07 | P2 | schema/compare | `compare_snapshots` `left`/`right` lack `SnapshotSelector` `oneOf` | runtime (`tools/list` + call) | fixed |
| CA-08 | P2 | schema/export | `export_dataset.fields` lacks `uniqueItems: true` | runtime (`tools/list` + call) | fixed |
| CA-09 | P2 | schema/get_snapshot | Result schema lacks `headers.maxProperties: 64` and `offset`/`length` minimum 0 | runtime (`tools/list`) + CLI test | fixed |
| CA-10 | P2 | schema/compare | `metadata_diff.changed.items` requires only `field`, docs require `field`/`left`/`right` | runtime (`tools/list` + call) | fixed |
| CA-11 | P2 | schema/docs | Quality `extraction.dropped` and `cancel_job` result `error` are under-specified in docs | runtime (`tools/list`) | fixed |
| CA-12 | P2 | errors/compare | `compare_snapshots` can return `E_NOT_IMPLEMENTED`, missing from both error lists | runtime | fixed |
| CA-13 | P2 | errors/extract | `extract_content` can return `E_ARTIFACT_CORRUPT`, missing from both error lists | runtime | fixed |
| CA-14 | P2 | errors/envelope | `E_INTERNAL` details omit documented `request_id` | runtime | fixed |
| CA-15 | P2 | errors/artifacts | `E_ARTIFACT_CORRUPT` on missing artifact file lacks `expected_sha256`/`actual_sha256` | runtime | fixed |
| CA-16 | P2 | errors/adapter | CLI exit code 2 maps to `E_INVALID_ARGUMENT`/`E_FORBIDDEN`, docs say `E_ADAPTER_ERROR` (or `E_PATH_NOT_FOUND`) | runtime | fixed |
| CA-17 | P2 | transport/http | Undocumented HTTP 406 and JSON-RPC `-32000`; undocumented 400/202/200 DELETE behavior | runtime (raw HTTP) | fixed |
| CA-18 | P2 | replay/get_snapshot | Short timestamps are prefix ranges (earliest match), not exact timestamps | runtime | fixed |
| CA-19 | P2 | idempotency | Failed/cancelled retry with `resume:false` throws instead of returning existing job status | runtime | fixed |
| CA-20 | P2 | budgets/rate | `JOB_SUBMIT_RPM` not enforced on stdio | runtime | fixed |
| CA-21 | P2 | docs/adapter | CLI adapter mapping tables omit flags the adapter actually passes | runtime (argv log + `--help`) | fixed |
| CA-22 | P2 | docs/adapter | `replay()` listed in §8.1 but absent from `ExecutionAdapter`/`CliExecutionAdapter` | static | fixed |
| CA-23 | P2 | services/list | Internal `list` methods ignore `cursor` and always return `next_cursor: null` | static | fixed |
| CA-24 | P2 | artifacts/open | `ArtifactService.open` reads the whole file into memory instead of streaming verification | static | fixed |
| CA-25 | P2 | budgets/sync | `get_snapshot`/`compare_snapshots` use 120 s adapter timeout, docs say 60 s sync budget | static | fixed |
| CA-26 | P2 | jobs/validate | Sync validate holds a 90 s lease without heartbeat; reaper marks it `interrupted` at 90 s while it runs to 120 s | runtime | fixed |
| CA-27 | P2 | budgets/report | 64 MiB report-artifact caps for validate/quality are not enforced (1 GiB artifact limit applies) | static | fixed |
| CA-28 | P2 | adapter/temp | Sync temp dirs use `tmp/<request_id>` instead of documented `tmp/<job_id>` | static | fixed |
| CA-29 | P2 | docs/CI | §8.2 claims CLI JSON fixtures and a native+js CLI contract test in CI; CI builds native only | static | fixed |
| CA-30 | P2 | provenance | `source_commit` only comes from `MOON_WARC_SOURCE_COMMIT`, not build-time git commit | runtime | fixed |
| CA-31 | P2 | artifacts/partial | Partial artifacts are never created; `partial` is always `false` | static + observed | fixed |
| CA-32 | P2 | envelope/inline | Quality inline trimming drops examples/domains/warnings without setting a `truncated` flag | static | fixed |

## 2. Method and environment

- Toolchain: Node `v24.24.0`, npm `11.21.3`, MoonBit `1.0.0-rc3+59b6157b9`.
- Builds: `moon build cmd/moon-warc --target native --release` → `moon-warc 0.9.0`; `cd mcp && npm ci && npm run build` → `dist/`.
- `tools/list` captured over stdio and HTTP; the HTTP `tools` array is byte-identical to stdio. 12 tools, protocol `2025-11-25`, `serverInfo` `moon-warc-mcp 0.9.0`. Annotations, titles, tool order, and `UNTRUSTED_NOTE` in descriptions match `tools.md` §1.
- Runtime probes:
  - stdio JSON-RPC client (`initialize` → `notifications/initialized` → `tools/call`) against `node mcp/dist/index.js --transport stdio` with a temporary `MOON_WARC_HOME` and `MOON_WARC_ROOTS=<repo>`.
  - HTTP server `node mcp/dist/index.js --transport http --host 127.0.0.1 --port <port>` with `MOON_WARC_HTTP_TOKEN` and `MOON_WARC_ROOTS=<repo>`; raw `http.request` probes for transport-level behavior.
  - CLI wrappers via `MOON_WARC_BIN` to observe child argv/env and to inject failure modes (`unknown command`, invalid JSON output, exit 2 usage error, slow validate).
  - CLI formula checks: `moon-warc index mcp/acceptance/fixtures/history.warc --format jsonl --archive-id arc_06HASMH88JZDNK32RY3C4Z6P44 -o <tmp>/index.jsonl`; `moon-warc dedup <corpus.jsonl> --method exact --keep first --preview-clusters 5 -o <tmp>/out.jsonl --report <tmp>/report.json --json`.
- Probe volume: 89 + 45 + 11 stdio tool calls (plus a 25-call stdio rate probe), 35 HTTP tool calls, 14 wrapper-script calls, 8 raw HTTP requests, and one 100 s validate-lease probe (1 validate call + 3 status polls). All probe outputs were captured outside the repository.
- Baseline tests on the audited commit: `cd mcp && npm test` (see §7). No source files were modified.

## 3. Findings

### CA-01 — P0 — CLI child environment leaks the HTTP bearer token

**Contract.** `docs/mcp/application-api.md:1188` (§8.2 Minimal environment): "`PATH`, `HOME`, `TMPDIR`, `LANG=C.UTF-8`, and explicit `MOON_WARC_*` variables. Never pass bearer tokens, API keys, or unrelated host environment variables to the child."

**Implementation.** `mcp/src/adapter/cli.ts:67-91` (`minimalEnv`). Lines 74-78 copy every environment variable whose name starts with `MOON_WARC_` into the child environment. `MOON_WARC_HTTP_TOKEN` is the server's bearer token bootstrap variable (`mcp/src/config.ts:348`, validated in `mcp/src/auth/tokens.ts:130`), so it is passed to every CLI child.

**Reproduction.** Set `MOON_WARC_BIN` to a wrapper that logs `env` and then `exec`s the real CLI. Start the server over stdio with `MOON_WARC_HTTP_TOKEN=mwc_<redacted>` (or over HTTP with the same variable), then call any CLI-backed tool (for example `inspect_archive` or `extract_content`). The wrapper log contains:

```
MOON_WARC_HTTP_TOKEN=mwc_<redacted>
```

Observed over both stdio and HTTP; over HTTP the wrapper was invoked twice and logged the token both times. The token value is redacted here; the probe used a synthetic test token.

**Impact.** A security boundary violation: the bearer token is exposed to the CLI process environment (visible to `/proc/<pid>/environ`, crash dumps, or any wrapper/alternate binary selected by `MOON_WARC_BIN`). The CLI does not need the token. Fix by allowlisting only the `MOON_WARC_*` variables the CLI actually uses (for example `MOON_WARC_HOME`, `MOON_WARC_ROOTS`, `MOON_WARC_BIN`, log level) and never forwarding `MOON_WARC_HTTP_TOKEN` or other credential variables.

**Status.** Fixed (D-057): `minimalEnv` now builds the child environment from an explicit allowlist (`PATH`, `HOME`, `TMPDIR`, `LANG=C.UTF-8`, `MOON_HOME`, and Windows-only system variables); no `MOON_WARC_*` variables are forwarded. Regression test covers `MOON_WARC_HTTP_TOKEN` and asserts no `MOON_WARC_` variable reaches the child.

### CA-02 — P1 — `validate_archive` async jobs never execute and block concurrency

**Contract.** `docs/mcp/tools.md:560-572` declares `validate_archive` job-capable with `async`, `wait_seconds`, and `resume`; `docs/mcp/application-api.md:495-514` (§6.1.3) says "Submit a job (`tool_name = "validate_archive"`), or reuse/resume per idempotency. Worker runs `moon-warc validate ...`" and "if the job is still running after `wait_seconds`, return `status: "accepted"`."

**Implementation.**
- `mcp/src/services/archive.ts:579-581`: when `async === true` or `wait_seconds === 0`, returns `{ status: "accepted", job }` immediately after inserting the job row.
- `mcp/src/services/jobs.ts:161-166` registers executors; `mcp/src/services/corpus.ts:293-304` registers executors only for `extract_content`, `analyze_corpus_quality`, `deduplicate_corpus`, and `export_dataset`. No executor is registered for `validate_archive`.
- `mcp/src/services/jobs.ts:220-242`: the worker loop claims jobs only for `toolNames = [...this.executors.keys()]`, so a queued `validate_archive` job is never claimed.
- `mcp/src/store/sqlite.ts:422-432`: `countActiveJobs` counts `queued`, `running`, and `cancelling`; `mcp/src/services/jobs.ts:535-555` rejects new submissions when the agent has 2 active jobs.

**Reproduction.** On stdio, call:

```json
{"name":"validate_archive","arguments":{"archive_id":"<registered archive>","async":true}}
```

Observed: `ok:true`, `status:"accepted"`, `job.state:"queued"`, `job_id:"job_06HASNB49BXT0EVA2K7M2Z6984"`. Polling `get_job_status` after 1.5 s and 4.5 s returns `state:"queued"`, `attempt:0`, `result:null`. The same happens with `wait_seconds:0` (`job_06HASNBNXH8G2GECZBEHRQGT34`). A subsequent `validate_archive` call (sync) returns `E_RATE_LIMITED` with `details: {"scope":"agent","retry_after_ms":1000,"limit":"MAX_CONCURRENT_JOBS_PER_AGENT","max":2}` because the two stuck queued jobs occupy both agent slots.

**Impact.** The documented async workflow for `validate_archive` is broken: accepted jobs never run, never fail, and permanently consume the agent's two concurrency slots until cancelled. `resume:true` on a failed/cancelled validate job also transitions it to `queued` and gets stuck for the same reason. Fix by registering a `validate_archive` executor (or by executing the job through the existing `executeValidate` path from the worker) and ensuring queued jobs of job-capable tools are always claimable.

**Status.** Fixed (D-058): `ArchiveServiceImpl` registers a `validate_archive` worker executor (shared `performValidate` path); async/`wait_seconds:0` accepted jobs wake the worker and execute to completion, and synchronous paths claim the job before any worker can. Regression tests cover async and `wait_seconds:0` completion, concurrency-slot release, and cancellation/resume.

### CA-03 — P1 — `get_job_status` ignores `include_result` / `include_artifacts` when `wait_seconds > 0`

**Contract.** `docs/mcp/tools.md:1787-1788` defines `include_result` (default `true`) and `include_artifacts` (default `true`) as inputs to `get_job_status`; `docs/mcp/application-api.md:1073` says `get` honors them (`include_result` defaults true; `include_artifacts` defaults true).

**Implementation.** `mcp/src/tools/registry.ts:605-615`: when `wait_seconds > 0`, the handler calls `engine.jobs.wait({ job_id, wait_seconds }, ctx)` and does not pass `include_result`/`include_artifacts`. `mcp/src/services/jobs.ts:771-788`: `wait` calls `this.get({ job_id: input.job_id }, ctx)`, which defaults both flags to `true`.

**Reproduction.** After an `extract_content` job succeeds, call:

```json
{"name":"get_job_status","arguments":{"job_id":"job_06HASM7S6309KAM9Z5KM4C434C","wait_seconds":1,"include_result":false,"include_artifacts":false}}
```

Observed: `state:"succeeded"`, full `result` object (summary, documents_preview, artifact), and `artifacts:[{artifact_id:"art_06HASM7T5ZCJ2W6VMKH44PD4T0",...}]`. The same call without `wait_seconds` returns `result:null` and `artifacts:[]`.

**Impact.** Callers cannot suppress result/artifact payloads in long-poll mode; a metadata-only poll receives potentially large result data (subject to inline trimming) and artifact references. Fix by threading the two flags through `JobService.wait` into `get`.

**Status.** Fixed (D-059): `JobService.wait` accepts and forwards `include_result`/`include_artifacts` to `get`; the `get_job_status` handler passes both in long-poll mode. Regression test with `wait_seconds > 0` asserts `result: null`/`artifacts: []` when suppressed and populated when enabled.

### CA-04 — P1 — Archive-source `analyze_corpus_quality` silently clamps extraction to 100,000 documents

**Contract.** `docs/mcp/tools.md:1386` (§10 Size limits): "`max_documents` 1–1,000,000 (default 100,000)"; `docs/mcp/application-api.md:858` (§6.4.2 input) and `:899` (Budgets: "documents ≤ 1,000,000") allow up to 1,000,000.

**Implementation.** `mcp/src/services/corpus.ts:882`:

```ts
const maxDocs = Math.min(input.max_documents ?? 100000, 100000);
```

The internal `extract` call for an archive source is capped at 100,000 regardless of the requested `max_documents`; the `quality` call receives the original value.

**Reproduction.** Use a wrapper that logs argv and execs the real CLI. Call `analyze_corpus_quality` with `archive_id` and `max_documents: 200000`. The wrapper log shows:

```
extract --json --dedup none --min-chars 80 --max-chars 500000 --max-docs 100000 --max-body-bytes 2097152 --artifact-format jsonl -o .../corpus.jsonl -- <blob>
quality --json --preview-examples 5 --max-documents 200000 -- .../corpus.jsonl
```

**Impact.** For archives with more than 100,000 extracted documents, the quality report silently analyzes only the first 100,000 even though the schema and budgets allow 1,000,000; `documents` and all metrics reflect the truncated set with no warning or error. Fix by using the requested `max_documents` (up to 1,000,000) for the internal extraction, or by documenting/enforcing the lower cap consistently.

**Status.** Fixed (D-060): the service clamp was removed and the CLI `extract --max-docs` limit now accepts `[1, 1000000]`, matching the documented `analyze_corpus_quality.max_documents` cap. Regression test logs CLI argv for `max_documents: 200000` and asserts both `--max-docs` and `--max-documents` receive 200000.

### Host compatibility — Cline 3.0.77 rejects `register_archive` `metadata.propertyNames`

**Finding.** `mcp/acceptance/hosts.json` records that Cline 3.0.77 fails to load the server with `JSON Schema propertyNames that does not use a string schema`, because `register_archive`'s emitted `metadata.propertyNames` is `{maxLength: 64}` without `type: "string"`.

**Status.** Fixed (D-061): `tools/list` now normalizes emitted `propertyNames` subschemas to include `type: "string"` while keeping the Zod validation unchanged. Regression test asserts `metadata.propertyNames` is `{type: "string", maxLength: 64}` and that over-long keys still fail validation.

### CA-05 — P2 — `outputSchema` is not the documented envelope schema

**Contract.** `docs/mcp/tools.md:93-134` defines the envelope JSON Schema "used as the base of every tool's `outputSchema`": `oneOf` of a success branch (`required: ["ok","status","result","job","provenance","warnings"]`, `additionalProperties: false`, `ok: {const: true}`, `result` non-null when `status: completed`, `job` null when completed, `job` non-null and `result` null when accepted) and an error branch (`required: ["ok","error","provenance"]`, `additionalProperties: false`, `ok: {const: false}`).

**Implementation.** `mcp/src/result.ts:612-671` (`ENVELOPE_ALLOF`, `makeResultSchema`) and `mcp/src/tools/registry.ts:916-932` (patches `outputSchema.allOf = ENVELOPE_ALLOF`). The emitted schema is a flat object with `required: ["ok","provenance"]`, `additionalProperties: false`, properties `ok` (boolean, not const), `status` (optional), `result` (nullable, optional), `job` (nullable, optional), `error` (optional), `provenance`, `warnings` (optional), plus an `allOf` with one conditional (`if ok const true then required status and oneOf completed/accepted; else required error`). It does not use `oneOf` branches, does not make `ok` a const, does not require the six success keys or the three error keys, and does not forbid `error` on success or success fields on error in the JSON Schema (the runtime `superRefine` does enforce those, but the advertised schema does not).

**Reproduction.** Capture `tools/list` over stdio or HTTP and inspect any tool's `outputSchema`. Observed for all 12 tools:

```
type: object
required: ["ok","provenance"]
properties: ok, status, result, job, error, provenance, warnings
allOf: [{ if: {properties:{ok:{const:true}}}, then: {required:["status"], oneOf:[...]}, else: {required:["error"]} }]
```

**Impact.** Hosts that validate `structuredContent` against `outputSchema` accept envelopes the contract forbids (for example `ok:true` with `error`, or `ok:false` with `status`/`result`/`warnings`), and the schema does not express the documented success/error branch exclusivity. Runtime output is valid, so this is a schema-emission mismatch.

### CA-06 — P2 — Input/output schemas use draft-07, omit all defaults, and use `anyOf` where docs use `oneOf`/type arrays

**Contract.** `docs/mcp/tools.md:7`: "Input schemas are JSON Schema 2020-12". The tool schemas throughout `tools.md` use `"$schema": "https://json-schema.org/draft/2020-12/schema"` (for example `:97`), `default` keywords (for example `:323`, `:449`, `:564-572`, `:688-689`, `:818-820`, `:943-946`, `:1083-1096`, `:1272-1281`, `:1448-1458`, `:1604-1621`, `:1786-1788`, `:1896`), `oneOf` for `SnapshotSelector` (`:260-264`) and `register_archive.source` (`:300`), and `"type": ["integer","null"]` style unions (for example `split_bytes` at `:1615`).

**Implementation.** The SDK (`@modelcontextprotocol/sdk` 1.32.3) converts Zod schemas with `zod-to-json-schema`, which sets `"$schema": "http://json-schema.org/draft-07/schema#"` (`mcp/node_modules/zod-to-json-schema/dist/esm/zodToJsonSchema.js:73`). The Zod schemas in `mcp/src/tools/schemas.ts` use `.optional()` without `.default()`, so no `default` keyword is emitted; `z.union` emits `anyOf` (for example `register_archive.source` at `schemas.ts:40`, `export_dataset.split_bytes` at `schemas.ts:225`).

**Reproduction.** `tools/list` over stdio or HTTP:
- Every tool's `inputSchema.$schema` and `outputSchema.$schema` is `http://json-schema.org/draft-07/schema#`.
- No `default` keyword appears anywhere in any of the 12 input schemas (checked recursively).
- `register_archive.inputSchema.properties.source` is `{"anyOf":[{"type":"object",...path...},{"type":"object",...url...}]}` with no `oneOf`.
- `export_dataset.inputSchema.properties.split_bytes` is `{"anyOf":[{"type":"integer","minimum":1048576,"maximum":1073741824},{"type":"null"}]}`.
- Nullable fields such as `get_snapshot` result `http_status` are `{"anyOf":[{"type":"integer"},{"type":"null"}]}` instead of `{"type":["integer","null"]}`.

**Impact.** Schema consumers see a different JSON Schema dialect, lose documented defaults, and must handle `anyOf` where the contract says `oneOf`/type arrays. Runtime defaults still apply in the handlers, but the advertised schema is not the documented one.

### CA-07 — P2 — `compare_snapshots` `left`/`right` lack the `SnapshotSelector` `oneOf`

**Contract.** `docs/mcp/tools.md:941-942` uses `"left": {"$ref": "#/$defs/SnapshotSelector"}` and `"right": ...`; `SnapshotSelector` (`:250-264`) requires `archive_id` and has `oneOf: [{"required":["snapshot_id"]},{"required":["url"]}]`.

**Implementation.** `mcp/src/tools/schemas.ts:113-120` defines `selectorSchema` with optional `snapshot_id`/`url` and no refinement; `compareInputSchema` (`:121-130`) uses it for both sides. The emitted schema for `left` is `{"type":"object","properties":{...},"required":["archive_id"],"additionalProperties":false}` with no `oneOf`; `right` is `{"$ref":"#/properties/left"}`. Runtime `resolveSnapshot` (`mcp/src/services/replay.ts:369-376`) enforces exactly one of `snapshot_id`/`url`.

**Reproduction.** `tools/list` → `compare_snapshots.inputSchema.properties.left` has no `oneOf`. Call `compare_snapshots` with `left: {archive_id}` and `right: {archive_id, url}` → `E_INVALID_ARGUMENT` `details: {"field":"snapshot_id","reason":"exactly_one_selector"}`. This is new beyond D-039 (which covers `get_snapshot`/`analyze_corpus_quality` top-level `oneOf` and `register_archive.metadata` `maxProperties`).

### CA-08 — P2 — `export_dataset.fields` lacks `uniqueItems: true`

**Contract.** `docs/mcp/tools.md:1609`: `fields` has `"uniqueItems": true`.

**Implementation.** `mcp/src/tools/schemas.ts:221` uses `.refine((value) => new Set(value).size === value.length, "fields must be unique")`; Zod refinement is not represented in the emitted JSON Schema. The emitted `fields` schema is `{"type":"array","items":{"type":"string","enum":[...]},"minItems":1,"maxItems":17}` with no `uniqueItems`.

**Reproduction.** `tools/list` → `export_dataset.inputSchema.properties.fields` has no `uniqueItems`. Call `export_dataset` with `fields: ["url","url"]` → SDK schema validation rejects with `MCP error -32602: Input validation error: ... fields must be unique at fields` (no envelope; see D1).

### CA-09 — P2 — `get_snapshot` result schema lacks `headers.maxProperties: 64` and `offset`/`length` minimum 0

**Contract.** `docs/mcp/tools.md:846-849`: `offset` and `length` have `"minimum": 0`; `headers` has `"maxProperties": 64`.

**Implementation.** `mcp/src/result.ts:262-265`: `offset: z.number().int()`, `length: z.number().int()`, `headers: z.record(z.string().max(1024))` (no `.nonnegative()` on these two fields, no max-key refinement). The emitted schema is `{"type":"integer"}` for `offset`/`length` and `{"type":"object","additionalProperties":{"type":"string","maxLength":1024}}` for `headers`. The CLI caps headers at 64 (`cmd/moon-warc/v09_wbtest.mbt:291` asserts `build_headers(many).length() == 64`).

**Reproduction.** `tools/list` → `get_snapshot.outputSchema.properties.result.anyOf[0].properties.{offset,length,headers}` as above. Runtime `get_snapshot` output has non-negative offsets and at most 64 headers, so this is a schema-emission gap.

### CA-10 — P2 — `compare_snapshots` `metadata_diff.changed.items` required list is incomplete

**Contract.** `docs/mcp/tools.md:970-972`: each changed item requires `["field","left","right"]`.

**Implementation.** `mcp/src/result.ts:287-297`: the Zod object has `field`, `left`, `right` but no `.required()` distinction; `left`/`right` are `z.unknown()` (optional in Zod), so the emitted schema has `"required": ["field"]` only.

**Reproduction.** `tools/list` → `compare_snapshots.outputSchema.properties.result.anyOf[0].properties.metadata_diff.properties.changed.items.required` is `["field"]`. Runtime output always includes all three: `compare_same_archive_text` returned `[{"field":"timestamp","left":"20260101000000000","right":"20260301000000000"}, ...]`.

### CA-11 — P2 — Quality `extraction.dropped` and `cancel_job` result `error` are under-specified in docs

**Contract.** `docs/mcp/tools.md:1357` defines `extraction.dropped` as `{"type":"object"}`; `docs/mcp/tools.md:1926` defines `cancel_job` result `error` as `{"type":["object","null"]}`.

**Implementation.** `mcp/src/result.ts:421-430` emits a strict `extraction` object whose `dropped` requires all eight fields (`non_html`, `http_status`, `too_short`, `low_quality`, `language`, `exact_dup`, `near_dup`, `unsupported_encoding`) with `additionalProperties: false`. `mcp/src/result.ts:559-565,590-596` emits `cancel_job` result `error` as `anyOf` of a strict `{code,message,retryable,details?}` object (no `request_id`) or `null`.

**Reproduction.** `tools/list` → `analyze_corpus_quality.outputSchema...extraction.anyOf[0].properties.dropped` has the eight required fields; `cancel_job.outputSchema...error` has the strict object. Runtime quality output includes all eight fields (`quality_artifact` probe). Docs should specify the exact shape (or the implementation should relax it).

### CA-12 — P2 — `compare_snapshots` can return `E_NOT_IMPLEMENTED`, omitted from both error lists

**Contract.** `docs/mcp/tools.md:1016` (§6 Errors) lists `E_INVALID_ARGUMENT`, `E_NOT_FOUND`, `E_FORBIDDEN`, `E_ARCHIVE_CORRUPT`, `E_LIMIT_EXCEEDED`, `E_BUDGET_EXCEEDED`, `E_ADAPTER_ERROR`, `E_INTERNAL`; `docs/mcp/application-api.md:706` (§6.3.2 Errors) lists the same without `E_NOT_IMPLEMENTED`.

**Implementation.** `mcp/src/adapter/cli.ts:701-706`: when the CLI exits 2 with `unknown command` for `snapshot`, it throws `E_NOT_IMPLEMENTED` with `details: {capability:"snapshot", adapter:"cli"}`. `compare_snapshots` calls `adapter.snapshot` twice (`mcp/src/services/replay.ts:427` and `:502`), so an older CLI without `snapshot` surfaces `E_NOT_IMPLEMENTED` from `compare_snapshots`.

**Reproduction.** Set `MOON_WARC_BIN` to a wrapper that prints `unknown command: snapshot` to stderr and exits 2 for `snapshot`, then call `compare_snapshots` with two valid selectors. Observed: `ok:false`, `error.code:"E_NOT_IMPLEMENTED"`, `details:{"capability":"snapshot","adapter":"cli"}`.

### CA-13 — P2 — `extract_content` can return `E_ARTIFACT_CORRUPT`, omitted from both error lists

**Contract.** `docs/mcp/tools.md:1173` (§7 Errors) and `docs/mcp/application-api.md:843` (§6.4.1 Errors) omit `E_ARTIFACT_CORRUPT`.

**Implementation.** `mcp/src/services/corpus.ts:192-212` (`readJsonlLines`) throws `E_ARTIFACT_CORRUPT` when the corpus artifact cannot be read/decompressed; `:785-793` throws `E_ARTIFACT_CORRUPT` with `details: {stage:"extract_preview", ...}` when the extracted JSONL contains invalid JSON.

**Reproduction.** Set `MOON_WARC_BIN` to a wrapper that, for `extract`, writes `not-json` to the `-o` path and exits 0 with a valid stats JSON on stdout. Call `extract_content`. Observed: `ok:false`, `error.code:"E_ARTIFACT_CORRUPT"`, `message:"Corpus artifact contains invalid JSON."`, `details:{"stage":"extract_preview","job_id":"job_06HASNC3BGDE02MCDRXR1HYQWR","state":"failed","attempt":1,"max_attempts":3}`.

### CA-14 — P2 — `E_INTERNAL` details omit documented `request_id`

**Contract.** `docs/mcp/application-api.md:242` (§3 error table): `E_INTERNAL` details `request_id`.

**Implementation.** `mcp/src/tools/envelope.ts:113-144` (`makeErrorEnvelope`) always puts `request_id` at the top level of `error` and only copies `params.error.details` into `details`; `mcp/src/services/helpers.ts:130-143` (`ensureBlob`) throws `E_INTERNAL` without details.

**Reproduction.** Register an archive, delete its blob under `$MOON_WARC_HOME/tenants/<tenant>/blobs/...`, then call `inspect_archive`. Observed: `error.code:"E_INTERNAL"`, `message:"Archive blob is missing from the managed store."`, `details` absent/null; top-level `error.request_id` is present.

### CA-15 — P2 — `E_ARTIFACT_CORRUPT` on missing artifact file lacks documented hash details

**Contract.** `docs/mcp/application-api.md:235`: `E_ARTIFACT_CORRUPT` details `artifact_id`, `expected_sha256`, `actual_sha256`.

**Implementation.** `mcp/src/services/artifacts.ts:237-241` (`open`) and `:329-336` (`resolveFile`) throw `E_ARTIFACT_CORRUPT` with `details: {artifact_id}` only when the file is missing; the hash-mismatch branches (`:242-250`, `:337-345`) do include `expected_sha256`/`actual_sha256`.

**Reproduction.** Extract a corpus artifact, delete its file under `$MOON_WARC_HOME/tenants/<tenant>/artifacts/<artifact_id>/`, then call `analyze_corpus_quality` with `corpus_artifact_id`. Observed: `error.code:"E_ARTIFACT_CORRUPT"`, `message:"Artifact file is missing."`, `details:{"artifact_id":"art_06HASMHEQ9MZR3K0XG6P011GS0"}`.

### CA-16 — P2 — CLI exit code 2 mapping differs from the documented mapping

**Contract.** `docs/mcp/application-api.md:1190` (§8.2): "`2` → `E_PATH_NOT_FOUND` if stderr indicates a missing file, else `E_ADAPTER_ERROR`". `docs/mcp/tools.md:662` (validate mapping) says exit `2` → `E_ADAPTER_ERROR`.

**Implementation.** `mcp/src/adapter/cli.ts:716-744` (`corpusFailure`): exit 2 with `unknown command` → `E_NOT_IMPLEMENTED`; exit 2 with missing-file text → `E_PATH_NOT_FOUND`; exit 2 with permission text → `E_FORBIDDEN`; all other exit 2 → `E_INVALID_ARGUMENT` (not `E_ADAPTER_ERROR`).

**Reproduction.** Set `MOON_WARC_BIN` to a wrapper that, for `extract`, prints `usage: moon-warc extract <path> ...` to stderr and exits 2. Call `extract_content`. Observed: `error.code:"E_INVALID_ARGUMENT"`, `message:"usage: moon-warc extract <path> ..."`. A permission-denied wrapper would yield `E_FORBIDDEN`.

### CA-17 — P2 — HTTP transport returns undocumented 406 and JSON-RPC `-32000`; other transport statuses undocumented

**Contract.** `docs/mcp/application-api.md:244-248` (§3 Transport mapping) lists HTTP `401`, `403`, `404`, `405`, `413`, `415`, `421`, `429`, `500`/`503` and JSON-RPC `-32700`, `-32600`, `-32601`, `-32602`, `-32603`.

**Implementation.** `mcp/src/transport/http.ts:372-459` returns `405` with JSON-RPC `-32000` for GET/PUT, `415`, `413`, `400` with `-32700` for parse errors, and `429` with JSON-RPC `-32000` for token/job-submit rate limits. The SDK `StreamableHTTPServerTransport` returns `406` with JSON-RPC `-32000` when `Accept` does not include both `application/json` and `text/event-stream` (`mcp/node_modules/@modelcontextprotocol/sdk/dist/esm/server/webStandardStreamableHttp.js:476-477`). Notifications return `202` with an empty body, and `DELETE /mcp` returns `200` with an empty body.

**Reproduction.** Raw HTTP against `node mcp/dist/index.js --transport http`:
- `Accept: application/json` (or `*/*`, or `text/event-stream`) → `406`, body `{"jsonrpc":"2.0","error":{"code":-32000,"message":"Not Acceptable: Client must accept both application/json and text/event-stream"},"id":null}`.
- `GET /mcp` → `405`, `Allow: POST, DELETE`, JSON-RPC `-32000`; `PUT /mcp` → `405`, `-32000`.
- Malformed JSON body → `400`, JSON-RPC `-32700`.
- `notifications/initialized` → `202` empty body; `DELETE /mcp` → `200` empty body.
- Job-submit rate limit → `429`, JSON-RPC `-32000` with `data.code:"E_RATE_LIMITED"`; token rate limit → `429`, `-32000`.

**Impact.** Clients generated from the documented transport table will not expect 406 or `-32000`; the 406 requirement (both media types) is stricter than the docs. Either document these statuses/codes or map them to the documented set.

### CA-18 — P2 — Short `get_snapshot` timestamps are prefix ranges, not exact timestamps

**Contract.** `docs/mcp/application-api.md:604` (§6.3.1): `timestamp?: string; // with url: exact timestamp; omitted → latest capture of url`. `docs/mcp/tools.md:816` allows `^[0-9]{4,17}$`.

**Implementation.** `mcp/src/services/replay.ts:397-405`: only a 17-digit timestamp is treated as exact (`from = to = timestamp`); shorter timestamps are expanded to `from = padEnd(17,"0")`, `to = padEnd(17,"9")`, and `findSnapshotByUrl` returns the first match in that range.

**Reproduction.** With `history.warc` (captures at `20260101000000000`, `20260201000000000`, `20260301000000000`):
- `get_snapshot {archive_id, url:"https://history.test/page", timestamp:"202601"}` → `timestamp:"20260101000000000"`, `snapshot_id:"snap_VGA1WEQ7SB876WRPKSM7KYVQNM"`.
- `timestamp:"20260201"` → `timestamp:"20260201000000000"`, `snapshot_id:"snap_SZ6NW0EQN1ABBMSP8H7M2E0M10"`.
- `timestamp:"20260201000000000"` → same snapshot; `timestamp:"20260201000000"` (14 digits) → same snapshot.

**Impact.** A non-17-digit timestamp does not require an exact match; it returns the earliest capture in the implied period. If the contract intends prefix matching, `application-api.md:604` should say so; otherwise the resolver should require exact equality for any supplied timestamp.

### CA-19 — P2 — Failed/cancelled idempotency retries throw instead of returning the existing job status

**Contract.** `docs/mcp/application-api.md:338` (§5.3 table): "Present, same `request_hash` | job `interrupted`/`failed`/`cancelled`, `resume` false | Return the existing job handle/status; no new job".

**Implementation.** `mcp/src/services/corpus.ts:487-499`: for `failed` with `resume !== true`, `throw this.jobFailure(job)` (rethrows the stored error); for `cancelled` with `resume !== true`, throws `E_JOB_NOT_RESUMABLE`. `mcp/src/services/archive.ts:517-550` does the same for `validate_archive` (failed → stored error; cancelled → `E_JOB_NOT_RESUMABLE`; interrupted → accepted handle).

**Reproduction.** On stdio:
- `extract_content` with `require_valid:true` on an invalid archive and `idempotency_key:"audit-extract-invalid-01"` → `E_VALIDATION_FAILED`. Retrying the same call with the same key → `E_VALIDATION_FAILED` with `details:{"top_codes":["PAYLOAD_DIGEST_MISMATCH"],"error_count":1,"job_id":"...","state":"failed","attempt":1,"max_attempts":3}`.
- Start an async `extract_content`, cancel it, then retry with the same key and `resume:false` → `E_JOB_NOT_RESUMABLE` with `details:{"state":"cancelled","attempt":1,"max_attempts":3,"job_id":"..."}`.

**Impact.** The idempotency table promises a job handle/status for failed/cancelled retries; clients that retry to recover the job ID get an error envelope instead. Either update the table or return the existing job handle/status.

### CA-20 — P2 — `JOB_SUBMIT_RPM` is not enforced on stdio

**Contract.** `docs/mcp/application-api.md:294` (§4): `JOB_SUBMIT_RPM` default 20, hard cap 120, per agent. `:1072` (§6.5 submit): "enforce per-agent/per-tenant concurrency and job submit rate limits".

**Implementation.** `mcp/src/transport/http.ts:260-261` creates `jobLimiter` and `:429-459` checks it for job-submit requests; `mcp/src/services/jobs.ts:490-609` (`submit`) enforces concurrency (`countActiveJobs`) but has no submit-rate limiter. The stdio transport does not apply `jobLimiter`.

**Reproduction.** On stdio, issue 25 synchronous `extract_content` calls (each submits a job and waits) within one minute. Observed: 25/25 returned `ok:true`; no `E_RATE_LIMITED`. Over HTTP, the 21st job-submit request returns `429` with `E_RATE_LIMITED` (`details.scope:"agent"`).

**Impact.** The documented per-agent submit rate limit is transport-dependent; stdio clients can submit unlimited jobs. Enforce the limiter in `JobService.submit` (or in the stdio transport) so both transports share the same budget.

### CA-21 — P2 — CLI adapter mapping tables omit flags the adapter actually passes

**Contract.** `docs/mcp/tools.md:1254` (extract mapping) lists `--dedup`, `--min-chars`, `--max-chars`, `--max-docs`, `--url-prefix`, `--from`, `--to`, `--allowed-languages`, `--max-body-bytes`, `--artifact-format`; `:1431` (quality mapping) lists only `moon-warc quality <corpus.jsonl> --json`; `:1587` (dedup mapping) lists `--method`, `--simhash-max-hamming`, `--minhash-threshold`, `--keep`, `-o`, `--report`, `--json`; `:1769` (export mapping) lists `--format`, `--fields`, `--include-provenance`, `--split-bytes`, `-o`, `--manifest`, `--json`. `docs/mcp/application-api.md:1177-1178` (§8.1 dedup/quality rows) likewise omit the extra flags.

**Implementation / actual CLI.** `moon-warc extract --help` includes `--mime`, `--status-min`, `--status-max`; `moon-warc quality --help` includes `--preview-examples`, `--max-documents`, `-o`; `moon-warc dedup --help` includes `--preview-clusters`, `--max-documents`; `moon-warc export --help` includes required `--corpus-artifact-id`, `--name`, `--max-documents`, `--max-bytes`, `--archive-id`, `--archive-sha256`, `--no-provenance`. The adapter passes these flags (`mcp/src/adapter/cli.ts` extract/dedup/quality/export methods).

**Reproduction.** Wrapper argv log for `analyze_corpus_quality` with `max_documents:200000` and `extract_content` with filter flags:

```
extract --json --dedup none --min-chars 80 --max-chars 500000 --max-docs 5 --max-body-bytes 2097152 --artifact-format jsonl -o .../corpus.jsonl --url-prefix https://corpus.test/ --from 20260101 --to 20261231 --mime text/html --status-min 200 --status-max 299 --allowed-languages en -- <blob>
quality --json --preview-examples 5 --max-documents 200000 -- .../corpus.jsonl
```

**Impact.** Documentation-only mismatch; operators reading the mapping tables will not know which flags the adapter can emit (notably the required `--corpus-artifact-id` for export and the quality/dedup preview/max flags).

### CA-22 — P2 — `replay()` is listed in §8.1 but absent from the adapter interface

**Contract.** `docs/mcp/application-api.md:1180` (§8.1 Command mapping) lists `replay()` → `moon-warc replay <wacz-url> [--url <u>] [--timestamp <t>] [--tail-bytes <n>] --json`, availability v0.8.8.

**Implementation.** `mcp/src/adapter/types.ts:314-328` (`ExecutionAdapter`) has `inspect`, `validate`, `index`, `snapshot`, `extract`, `dedup`, `quality`, `export`, `killAll` — no `replay`. `mcp/src/adapter/cli.ts` has no `replay` method. `mcp/src/services/replay.ts:665-669` (`replayRemote`) throws `E_NOT_IMPLEMENTED` with `details:{capability:"replay_remote",adapter:"cli"}`.

**Reproduction.** Static: `grep -n "replay" mcp/src/adapter/types.ts mcp/src/adapter/cli.ts` returns no adapter method; `replayRemote` is not exposed as a tool in v0.9. Either remove the row or mark it v1.0/internal.

### CA-23 — P2 — Internal `list` methods ignore `cursor` and always return `next_cursor: null`

**Contract.** `docs/mcp/application-api.md:83-98` (§1.4): "All list endpoints use opaque keyset cursors"; `cursor` is bound to query parameters; invalid cursors → `E_INVALID_ARGUMENT`. §6.1 (`:360`), §6.5 (`:1030`), §6.6 (`:1093`, `:1133`) define `list` with `cursor` and `limit`.

**Implementation.** `mcp/src/services/archive.ts:768-777`, `mcp/src/services/jobs.ts:928-937`, `mcp/src/services/artifacts.ts:273-289`: each accepts `cursor` in the input type but never reads it, calls the store with `limit` only, and returns `{items, next_cursor: null, has_more: false, total_estimate: items.length}`.

**Reproduction.** Static: inspect the three methods; no `cursor` reference appears in their bodies. These services are internal in v0.9 (no MCP tool exposes them), but they are part of the documented Application API.

### CA-24 — P2 — `ArtifactService.open` reads the entire file into memory instead of streaming verification

**Contract.** `docs/mcp/application-api.md:1132` (§6.6): "verify SHA-256 before returning data (streaming verification for `open`; full verification for `readText` up to `max_bytes` default 1 MiB, max 16 MiB)".

**Implementation.** `mcp/src/services/artifacts.ts:227-271`: `open` calls `readFile(filePath)` (whole file), hashes the whole buffer, then returns `fileBytes.subarray(0, maxBytes)` if truncated. `readText` calls `open`.

**Reproduction.** Static: `mcp/src/services/artifacts.ts:237` `fileBytes = await readFile(filePath);`. For an artifact near the 1 GiB `MAX_ARTIFACT_BYTES` limit, `open` allocates the full file even when `max_bytes` is 1 MiB.

### CA-25 — P2 — `get_snapshot`/`compare_snapshots` use a 120 s adapter timeout, docs say 60 s sync budget

**Contract.** `docs/mcp/application-api.md:647` (§6.3.1 Budgets): "sync budget 60 s"; `:708` (§6.3.2 Budgets): "sync budget 60 s". (Search/inspect budgets are 120 s at `:464` and `:583`.)

**Implementation.** `mcp/src/config.ts:63` `DEFAULT_TIMEOUT_MS = 120_000`; `mcp/src/adapter/cli.ts:395` uses `options.timeoutMs ?? this.config.timeoutMs`; `mcp/src/services/replay.ts:427` and `:502` call `adapter.snapshot` without a 60 s override; `mcp/src/services/archive.ts:405` (`inspect`) and `mcp/src/services/search.ts:138` (`index`) also use the 120 s default.

**Reproduction.** Static: no 60 s timeout is passed for snapshot calls; the adapter timeout is 120 s by default. A slow snapshot wrapper sleeping 61–119 s would exceed the documented 60 s sync budget without `E_BUDGET_EXCEEDED`.

### CA-26 — P2 — Sync validate holds a 90 s lease without heartbeat; reaper marks it `interrupted` while it runs

**Contract.** `docs/mcp/application-api.md:289-290` (§4): `JOB_LEASE_SECONDS` 90, `JOB_HEARTBEAT_SECONDS` 15; `docs/mcp/job-artifact-model.md:137` describes worker heartbeat and cancellation. `docs/mcp/tools.md:620` / `application-api.md:514`: validate job wall clock ≤ 900 s.

**Implementation.** `mcp/src/services/archive.ts:620-760` (`executeValidate`) calls `this.jobs.startSync(job.job_id, ctx)`; `mcp/src/services/jobs.ts:610-636` sets `lease_expires_at = now + 90 s` and `lease_owner = "sync-worker"` but starts no heartbeat timer (the worker heartbeat at `jobs.ts:305-310` is only in `runJob`). The adapter timeout is 120 s (`config.ts:63`). The reaper runs every 30 s (`mcp/src/engine.ts:137`) and `reapExpiredLeases` marks running jobs with expired leases `interrupted`.

**Reproduction.** Set `MOON_WARC_BIN` to a wrapper that sleeps 95 s on `validate` and then execs the real CLI. Call `validate_archive` with `wait_seconds:60`. Observed:
- At 60.0 s: `validate_archive` returns `ok:true`, `status:"accepted"`, `job.state:"running"`.
- At 65.0 s: `get_job_status` → `state:"running"`, `attempt:1`.
- At 92.0 s: `get_job_status` → `state:"interrupted"`, `attempt:1`.
- At 100.0 s: `get_job_status` → `state:"succeeded"`, `attempt:1`.

The job was marked `interrupted` by the reaper at ~90 s while the in-process validate was still running; when it completed, `completeSync` overwrote the state to `succeeded` without checking the lease. A client that saw `interrupted` and called `resume:true` would queue a `validate_archive` job that never executes (CA-02).

**Impact.** Lease/heartbeat contract violation; transient `interrupted` state and possible duplicate resume attempts for long validates. Fix by heartbeating the sync lease or by running validate through the normal worker path with the existing heartbeat/wall-clock timer.

### CA-27 — P2 — 64 MiB report-artifact caps for validate/quality are not enforced

**Contract.** `docs/mcp/tools.md:620` (validate Size limits): "report artifact ≤ 64 MiB"; `:1386` (quality Size limits): "report artifact ≤ 64 MiB"; `docs/mcp/application-api.md:514` and `:899` repeat the 64 MiB cap.

**Implementation.** `mcp/src/services/archive.ts:686-729` (validate report) and `mcp/src/services/corpus.ts:956-981` (quality report) write `report.json` and call `artifacts.put` without a 64 MiB check. `mcp/src/services/artifacts.ts:143` hashes with `maxBytes: this.config.maxArtifactBytes`, and `mcp/src/config.ts:77` sets `DEFAULT_MAX_ARTIFACT_BYTES = 1024 * 1024 * 1024` (1 GiB). No 64 MiB constant exists in `mcp/src` (grep for `64 * 1024 * 1024` finds only `DEFAULT_MAX_SNAPSHOT_BODY_BYTES` at `config.ts:70`).

**Reproduction.** Static: inspect the two report-write paths and `artifacts.put`; a report between 64 MiB and 1 GiB would be accepted. (Not runtime-reproduced because generating a >64 MiB report requires a very large archive/corpus.)

### CA-28 — P2 — Sync temp dirs use `tmp/<request_id>` instead of `tmp/<job_id>`

**Contract.** `docs/mcp/application-api.md:1192` (§8.2 File safety): "temp directories are `0700`, files `0600`, created under `$MOON_WARC_HOME/tenants/<tenant_id>/tmp/<job_id>/`".

**Implementation.** Job paths use `job.job_id` (`mcp/src/services/corpus.ts:332`, `mcp/src/services/jobs.ts:463`), but sync paths use the request ID: `mcp/src/services/archive.ts:127` (`register_archive`), `:687` (validate `store_report`), `mcp/src/services/search.ts:134` (lazy index build) call `tmpDirFor(..., ctx.request_id)` / `requestId`.

**Reproduction.** Static: `tmpDirFor` (`mcp/src/services/helpers.ts:146-148`) appends its third argument; the three sync call sites pass `request_id`. Observed job temp dirs in wrapper argv logs are `.../tmp/job_<ULID>/...`, while sync temp dirs are `.../tmp/req_<ULID>/...`.

### CA-29 — P2 — §8.2 claims CLI JSON fixtures and a native+js CLI contract test in CI

**Contract.** `docs/mcp/application-api.md:1193` (§8.2 Contract tests): "each adapter method has JSON fixtures captured from the CLI and asserted against the adapter's TypeScript types; a CLI contract test runs in CI on native and js targets."

**Implementation.** `.github/workflows/ci.yml:135-169` (mcp job) builds the CLI only with `moon build cmd/moon-warc --target native --release` (`:150-151`), then runs `npm ci`, `npm run typecheck`, `npm test`, `npm run test:inspector`. `mcp/tests/` contains unit/integration tests and WARC fixtures; no adapter JSON fixture directory captured from the CLI and no `--target js` CLI contract test were found (`grep -rn "target.*js" mcp/tests mcp/scripts .github/workflows` matches only `ci.yml:82,84` for `cmd/main` and `examples/crawler_to_rag`).

**Reproduction.** Static: inspect `ci.yml` mcp job and `mcp/tests/`. Either add the claimed fixtures/test or correct the doc claim.

### CA-30 — P2 — `source_commit` only comes from `MOON_WARC_SOURCE_COMMIT`, not build-time git commit

**Contract.** `docs/mcp/application-api.md:159` (§1.6 Provenance): `source_commit?: string; // build-time git commit, if available`.

**Implementation.** `mcp/src/config.ts:288`: `const sourceCommit = env.MOON_WARC_SOURCE_COMMIT?.trim() || null;`; `mcp/src/services/provenance.ts:44`: adds `source_commit` only when `config.sourceCommit !== null`. No build-time git commit is embedded in the server.

**Reproduction.** Run the server normally (without `MOON_WARC_SOURCE_COMMIT`) and inspect any success envelope's `provenance`. Observed keys: `schema`, `tool`, `tool_version`, `contract_version`, `engine_version`, `moon_warc_version`, `adapter`, `request_id`, `tenant_id`, `agent_id`, `inputs_hash`, `generated_at`, `content_trust`, plus tool-specific fields — no `source_commit`. The acceptance scripts set `MOON_WARC_SOURCE_COMMIT` explicitly (`mcp/scripts/latency.mjs:128`, `throughput.mjs:150`).

### CA-31 — P2 — Partial artifacts are never created; `partial` is always `false`

**Contract.** `docs/mcp/application-api.md:348` (§5.3): "On resume, partial artifacts from the previous attempt are marked `partial: true` and deleted before the new attempt commits final artifacts." `docs/mcp/job-artifact-model.md:280`: "`partial` is `1` only for artifacts written by an in-progress attempt; partial artifacts are never returned by `get_job_status` as final artifacts and are deleted on cancel/resume/failure."

**Implementation.** `mcp/src/services/artifacts.ts:193` maps `input.partial ? 1 : 0`, but no caller passes `partial: true`: `grep -rn "partial:" mcp/src` matches only `artifacts.ts:193` (and result/helper mappings). `mcp/src/services/jobs.ts:280-301` tracks `createdArtifacts` and deletes them on cancel/failure instead of marking them partial. All observed artifact refs in probes have `"partial": false`.

**Reproduction.** Static: inspect `putArtifact` call sites (`mcp/src/services/corpus.ts:827,966,1056,1078,1185,1253`) and `jobs.ts:280-301`; runtime: any `get_job_status`/`extract_content` artifact ref shows `partial:false`. The `partial` column and GC path exist (`store/sqlite.ts:1201`) but are never populated.

### CA-32 — P2 — Quality inline trimming drops fields without a `truncated` flag

**Contract.** `docs/mcp/tools.md:1999` (§15.2 Inline size limit): "List/preview fields are truncated at their documented boundary and a `truncated`/`*_truncated` flag is set." `docs/mcp/tools.md:1380` (§10 Pagination): "`examples` capped by `preview_examples` (0–20, default 5) and inline size; full report in the artifact when `store_report: true`."

**Implementation.** `mcp/src/tools/envelope.ts:209-226` (`trimQualityExamples`) halves `examples`, then `domains`, then `warnings` until the envelope fits; it returns `true` but sets no `truncated`/`*_truncated` field. `:298` calls it in the inline-fit loop; if the envelope still exceeds `MAX_INLINE_BYTES`, `:308-312` throws `E_LIMIT_EXCEEDED`. The quality result schema has no `truncated` field.

**Reproduction.** Static: inspect `trimQualityExamples`; unlike `trimDedupClusters` (`:228-236`, sets `clusters_truncated = true`) and `trimExtractPreview`/`trimValidateDiagnostics` (set their flags), quality trimming is silent. A quality result with large `examples`/`domains`/`warnings` that exceeds 256 KiB will be silently reduced (and `domains`/`warnings` are not documented as inline-trimmable) with no flag; if still over limit, the call fails with `E_LIMIT_EXCEEDED` instead of returning a flagged truncated result.

## 4. Conformant areas verified

The following matched the contract in the probes (not exhaustive):

- `tools/list`: 12 tools, names, titles, annotations (`readOnlyHint`, `destructiveHint`, `idempotentHint`, `openWorldHint`), tool order, and `UNTRUSTED_NOTE` in descriptions; HTTP `tools` array byte-identical to stdio; protocol `2025-11-25`; `serverInfo` `moon-warc-mcp 0.9.0`.
- Envelope runtime output: success envelopes have exactly the six documented keys; error envelopes have exactly `ok`, `error`, `provenance`; `isError` matches `ok === false`; `content[0].text` is compact JSON of `structuredContent`; `content_trust` per tool matches §15.3; error envelopes never use `mixed`.
- Provenance: `schema`, `tool`, `tool_version`, `contract_version`, `engine_version`, `moon_warc_version`, `adapter`, `request_id`, `tenant_id`, `agent_id`, `inputs_hash`, `generated_at`, `content_trust`; tool-specific `archive_id`/`archive_sha256`/`snapshot_ids`/`job_id`/`artifact_ids`/`idempotency_replayed` as documented; `inputs_hash` excludes control fields.
- Deterministic IDs: `snapshot_id = "snap_" + Crockford32_16(SHA-256(archive_id + "\0" + offset + "\0" + length)[:16])` matched 12/12 records from `moon-warc index --format jsonl`; `cluster_id = "clu_" + Crockford32_16(SHA-256(kept_record_id)[:16])` matched 3/3 clusters from `moon-warc dedup --report`.
- HTTP auth/security: `401` with `WWW-Authenticate: Bearer` for missing/invalid/malformed tokens; `403` for disallowed Origin; `421` for disallowed Host; `404` unknown path; `405` GET/PUT; `415` content type; `413` body > 1 MiB with `E_LIMIT_EXCEEDED` details `{limit:"MAX_REQUEST_BODY_BYTES",max,actual}`; `400` parse error `-32700`; `429` token/job-submit with `Retry-After` and `E_RATE_LIMITED` details; scope enforcement (`reader` register → `E_FORBIDDEN` `required_scope:"write"`); HTTP path source → `E_FORBIDDEN` `reason:"http_path_source_forbidden"`; cross-agent `E_FORBIDDEN`; cross-tenant `E_NOT_FOUND`; SSRF blocks http scheme/credentials/loopback; path jail `E_PATH_OUTSIDE_ROOT` with `root_count`; `E_PATH_NOT_FOUND` basename; `E_UNSUPPORTED_FORMAT` with `detected:"unknown"`.
- Error details verified: `E_IDEMPOTENCY_CONFLICT` (`existing_job_id`/`existing_request_hash`), `E_JOB_NOT_CANCELLABLE` (`state`), `E_JOB_NOT_RESUMABLE` (`state`/`attempt`/`max_attempts`), `E_ARTIFACT_EXPIRED` (`artifact_id`/`expired_at`), `E_RATE_LIMITED` agent (`scope`/`retry_after_ms`/`limit`/`max`), `E_ARCHIVE_CORRUPT` inspect (`stage:"inspect"`), `E_VALIDATION_FAILED` (`top_codes`/`error_count`; `warning_count` gap is D6).
- Cancel behavior: queued/running/cancelled idempotent behavior; `grace_seconds:0` → `cancelling` with `poll_after_ms:500`; `grace_seconds:5` → `cancelled`; second cancel → `already_terminal:true`.
- Search pagination: cursor binding/mismatch/malformed, `from > to` → `E_INVALID_ARGUMENT`; `get_snapshot` both/neither selectors → `E_INVALID_ARGUMENT`; `compare_snapshots` cross-archive provenance omits `archive_id` and lists both `snapshot_ids`; compare text/metadata/auto/binary and `max_diff_bytes` 0/10; extract `preview_documents:0` → `preview_truncated:true`; dedup `preview_clusters:0` → `clusters:[]`, `clusters_truncated:true`; export fields/`include_provenance`/`split_bytes`; quality artifact/archive sources; validate invalid/truncated reports; inspect truncated → `E_ARCHIVE_CORRUPT` `stage:"inspect"`.

## 5. Known/tracked defects confirmed (not re-filed)

These are already tracked in `mcp/acceptance/{errors,budgets,provenance,security,retention,idempotency}.json` or `mcp/acceptance/defects.json`. They were observed during this audit and are referenced here for completeness; no new finding IDs were assigned.

| ID | Severity | Status | Confirmation in this audit |
| --- | --- | --- | --- |
| D1 | P1 | open | Schema validation errors return a bare MCP `isError:true` text result (`MCP error -32602: Input validation error...`) with no `structuredContent`/provenance, e.g. `register_archive` title > 256, `export_dataset` duplicate fields, `get_job_status` bad job_id. Also observed over HTTP: HTTP 200 with `isError:true` text, not JSON-RPC `-32602` error (the JSON-RPC mapping facet of the same defect). |
| D2 | P1 | open | Idempotent replay of job-capable tools reuses the original `request_id`/`generated_at` in provenance (observed on `extract_content` replay). |
| D3 | P1 | open | `MAX_DECOMPRESSED_BYTES` (8 GiB cumulative) not implemented/configurable (static; no 8 GiB counter in `mcp/src`). |
| D4 | P2 | open | `MAX_RECORDS` enforced only for search index records, not inspect/validate/extract (static). |
| D5 | P2 | open | `E_LIMIT_EXCEEDED` details shape gaps for `--max-documents`/`--max-bytes`, >64 parts, `MAX_BYTES` (observed/static). |
| D6 | P2 | open | `E_VALIDATION_FAILED` details omit `warning_count` (observed `extract_require_valid_invalid`: details has `top_codes`, `error_count`, `job_id`, `state`, `attempt`, `max_attempts`; no `warning_count`). |
| D7 | P2 | open | Orphan artifact directories (no DB row) are not garbage-collected (static). |
| D8 | P2 | open | Structured JSONL logs under `$MOON_WARC_HOME/logs/` not implemented (static). |
| D9 | P2 | open | Documented `MAX_RECORD_BYTES`, `MAX_HEADER_BYTES`, `WORKERS` limits do not match implementation (static). |
| D10 | P2 | open | Artifact sidecar provenance deletion is not detected and no fallback warning is logged (static). |
| D11 | P2 | open (MOON-113) | **Excluded per brief.** `tools.md` per-tool error lists for job-capable tools omit `E_RATE_LIMITED`; confirmed at runtime (`validate_archive` sync returned `E_RATE_LIMITED` agent max 2). Note: `application-api.md` §6.1.3/§6.4.1/§6.4.2/§6.4.3/§6.4.4 error lists also omit `E_RATE_LIMITED`; flagged for MOON-113, not re-filed. |
| D12 | P2 | open | Artifact sidecar provenance omits `archive_id` while the artifacts row links `archive_id` (observed in probe artifact sidecars). |
| D-035 | P2 | open | `error-matrix.mjs`/`exit-probe.mjs` target the old two-tool contract and are not in CI (static). |
| D-036 | P2 | open | `tools.md` DeduplicateResult examples use `sha256:` prefix for `content_sha256` while CLI emits bare hex (observed `content_sha256` bare hex in dedup report). |
| D-037 | P2 | open | Multi-member WACZ logical coordinate domain not explicitly documented in `job-artifact-model.md` §2 (static). |
| D-038 | P2 | accepted | Unknown identity fields (`tenant_id`/`agent_id`) rejected by SDK schema validation as JSON-RPC `-32602` rather than `E_INVALID_ARGUMENT` envelope (observed `inspect_bad_args`). |
| D-039 | P2 | accepted | `tools/list` JSON Schema lacks top-level `oneOf` for `get_snapshot`/`analyze_corpus_quality` and `maxProperties` for `register_archive.metadata` (observed). CA-07 is the separate `compare_snapshots` selector `oneOf` gap. |
| D-041 | P2 | open | MOON-101 corpus_eval P2s (out of scope for this audit; not re-checked). |
| D-042 | P2 | open | MOON-102 perf P2s (out of scope; not re-checked). |
| D-043 | P2 | open | Timestamp result schema is `z.string()` rather than 4–17 digit regex; malformed WARC `raw_date` fallback (static). |
| D-044 | P2 | open | MOON-91 P2-C nits: compare denial audit records only `left.archive_id`; `registerToolsOnServer` monkey-patches SDK private `_requestHandlers`; `myersDiff` fallback lacks `diff_mode` label (static). |

## 6. Out of scope / not verified

- Fixes: CA-05 – CA-32 are fixed in the follow-up MCP P2 alignment PR (schema emission, error details/mapping, cursor pagination, streaming artifact verification, 60 s sync snapshot budget, sync validate heartbeat, 64 MiB report cap, build-time source_commit, partial artifacts, quality truncation flags, and docs alignment). CA-01 – CA-04 are tracked by other threads.
- Not re-audited: core MoonBit CLI behavior beyond the MCP contract surface; acceptance metrics G1–G18; performance/latency/throughput; host compatibility (G2); MOON-101/102 internals (D-041/D-042).
- Static-only findings (CA-22 … CA-25, CA-27 … CA-29, CA-31, CA-32) were verified by code inspection and, where noted, CLI `--help`/tests; they were not all runtime-reproduced (large-report and 60 s-timeout scenarios would require heavy fixtures).
- The token value in CA-01 is redacted; the probe used a synthetic test token.

## 7. Verification run on the audited commit

- `moon build cmd/moon-warc --target native --release` → pass; `./_build/native/release/build/cmd/moon-warc/moon-warc.exe --version` → `moon-warc 0.9.0`.
- `cd mcp && npm ci && npm run build` → pass.
- `cd mcp && npm test` → exit 0; 158 tests: 141 pass, 0 fail, 17 todo (the todo tests are the known open defects D1/D2/D3/D4/D5/D6/D7/D8/D9/D10/D11/D12 and related gates).
- `python3 tools/gates/check_docs.py` → passed (`docs gates passed`).
- Probe scripts and raw outputs were kept outside the repository (scratch workspace) and are not committed; the report contains the exact calls and observed results needed to reproduce each finding.
