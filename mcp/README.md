# Moon-Warc MCP Server (v0.9)

A TypeScript [Model Context Protocol](https://modelcontextprotocol.io) server (official `@modelcontextprotocol/sdk` 1.32.3) that exposes the Moon-Warc archive engine over **stdio** (local) and **Streamable HTTP** (remote, bearer-token authenticated). The MoonBit core stays pure MoonBit; the server owns the MCP contract, SQLite metadata, content-addressed archive blobs, artifacts, jobs, and provenance, and calls the `moon-warc` CLI through `CliExecutionAdapter`.

This release ships all twelve v0.9 tools defined in `docs/mcp/tools.md`:

| Tool | Scope | Purpose |
|------|-------|---------|
| `register_archive` | `write` | Register a local `.warc` / `.warc.gz` / `.wacz` (stdio only, inside configured roots) or an HTTPS URL as an immutable archive. Streams bytes, computes `sha256:<hex>`, detects format, stores a managed blob, and returns a server-generated `archive_id` (`arc_<ULID>`). |
| `inspect_archive` | `read` | Summarize a registered archive: format, size, record count, WARC-Type distribution, offsets, WACZ container metadata. |
| `validate_archive` | `run` | Validate ISO 28500 WARC 1.0/1.1 (plus WARC/0.17) in `strict` or `compat` mode and verify WACZ 1.1.1 containers. Supports `idempotency_key`, `async`, `wait_seconds`, `resume`, and optional `validation_report` artifact storage. |
| `search_snapshots` | `read` | Search indexed snapshots by URL, URL/SURT prefix, URL substring, timestamp range, MIME, HTTP status, record type. Builds the snapshot index lazily via `moon-warc index`; deterministic `snapshot_id` values and keyset pagination. |
| `get_snapshot` | `read` | Fetch one snapshot's metadata and a bounded body preview by `snapshot_id` or `url` (+ optional `timestamp`; omitted means latest). Decodes chunked transfer encoding and gzip/deflate content encoding; `br`/`zstd` are returned raw with `decoded=false`. |
| `compare_snapshots` | `read` | Compare two snapshots (same or different archives): metadata diff, byte equality, token Jaccard similarity, bounded unified diff preview with a bounded Myers diff and linear fallback. Synchronous; no job or artifact. |
| `extract_content` | `run` | Extract clean text documents from an archive into a `corpus_jsonl` artifact (or `jsonl.gz`), with filters, dedup mode (`none`/`exact`/`simhash`/`minhash`/`hybrid`), preview, and async job support. |
| `analyze_corpus_quality` | `run` | Analyze a corpus artifact or archive source: document/char/language metrics, quality histogram, duplicate counts, and optional quality report artifact. |
| `deduplicate_corpus` | `run` | Deduplicate a corpus artifact with exact/SimHash/MinHash/hybrid matching and keep policies (`first`/`longest`/`highest_quality`); writes kept corpus + dedup report artifacts. |
| `export_dataset` | `run` | Export a corpus artifact as `jsonl`/`jsonl.gz` dataset parts with a `moon-warc.dataset/1` manifest, selected fields, optional per-record `_provenance`, and split-byte support. |
| `get_job_status` | `read` | Poll a durable job (state, attempt, progress, result/artifacts when terminal); supports bounded `wait_seconds`. |
| `cancel_job` | `cancel` | Request cancellation of a running/queued job with a grace period; idempotent for already-cancelled jobs. |

## Architecture

```mermaid
flowchart LR
  Host["MCP Host / Agent<br/>(Inspector, SDK client, raw JSON-RPC)"] -- "JSON-RPC 2.0 over stdio" --> Server["moon-warc-mcp<br/>(TypeScript, @modelcontextprotocol/sdk)"]
  Remote["Remote Agent<br/>(bearer token)"] -- "Streamable HTTP POST /mcp" --> Auth["HTTP transport<br/>(Host/Origin, auth, rate limits)"]
  Auth --> Server
  Server --> Engine["Engine<br/>(services, provenance, envelopes)"]
  Engine --> Store["SQLite metadata<br/>(node:sqlite, WAL, migrations)"]
  Engine --> Blobs["Content-addressed blobs<br/>$MOON_WARC_HOME/tenants/<tenant>/blobs/..."]
  Engine --> Adapter["CliExecutionAdapter<br/>(spawn shell:false, argv array)"]
  Adapter --> CLI["moon-warc CLI<br/>(native binary or moon run)"]
  CLI --> Archive["Archive file<br/>.warc / .warc.gz / .wacz"]
  Server -. "logs only" .-> Stderr["stderr"]
```

- **stdout is protocol-only**: JSON-RPC frames go to stdout; logs go to stderr (`[moon-warc-mcp] LEVEL message key=value`). `console.log/info/debug/warn` are redirected to stderr as a safety net.
- **Engine adapter**: `CliExecutionAdapter` resolves the CLI in this order:
  1. `MOON_WARC_BIN` (explicit path to a prebuilt native binary),
  2. auto-detected native binary under `<repo>/_build/native/{release,debug}/build/cmd/moon-warc/moon-warc[.exe]`,
  3. `moon run cmd/moon-warc --target native -- ...` (requires `moon` on `PATH`; `MOON_WARC_ENGINE=moon-run` forces this mode).
- **SQLite metadata**: `$MOON_WARC_HOME/metadata.sqlite3` with WAL, foreign keys, and versioned migrations (`tenants`, `agents`, `tokens`, `blobs`, `archives`, `snapshots`, `jobs`, `job_attempts`, `artifacts`, `idempotency_keys`, `audit_events`, `schema_migrations`).
- **Archive blobs**: `$MOON_WARC_HOME/tenants/<tenant>/blobs/sha256/<aa>/<bb>/<sha256>`; writes are fsynced and renamed into place. Blobs are content-addressed per tenant; `archive_id` is a server-generated `arc_<ULID>` so identical bytes registered by different tenants/agents get distinct archive IDs.
- **Artifacts**: `$MOON_WARC_HOME/tenants/<tenant>/artifacts/<artifact_id>/<filename>` with a `provenance.json` sidecar and SHA-256 verification on read.
- **Same contract for local and remote**: `Engine` + tool handlers are transport-agnostic; the Streamable HTTP transport only establishes identity (`tenant_id`, `agent_id`, `scopes`) from the bearer token and passes it into the same services and envelopes. Local `path` sources are rejected on HTTP with `E_FORBIDDEN`; remote registration uses SSRF-guarded HTTPS URLs.

## Transports

| Transport | Endpoint / command | Identity source | Local `path` sources |
|-----------|--------------------|-----------------|----------------------|
| stdio (default) | `node dist/index.js` | `MOON_WARC_TENANT_ID` / `MOON_WARC_AGENT_ID` / `MOON_WARC_SCOPES` (defaults `local` / `local` / all four scopes) | Allowed inside `MOON_WARC_ROOTS` |
| Streamable HTTP | `node dist/index.js --transport http --host 127.0.0.1 --port 8787` → `POST /mcp` | Bearer token claims (`tenant_id`, `agent_id`, `scopes`, expiry, revocation) | Rejected with `E_FORBIDDEN` (`details.reason = "http_path_source_forbidden"`) |

Both transports expose the same twelve tools, input/output schemas, `moon-warc.mcp/1` envelopes, provenance, error codes, and audit rows. The HTTP transport is **stateless**: every request is independent, no `Mcp-Session-Id` is issued, and explicit IDs (`archive_id`, `job_id`, `artifact_id`, `snapshot_id`) carry all state. `Mcp-Session-Id` is never used for authorization. The server negotiates protocol revision `2025-11-25` with `@modelcontextprotocol/sdk` 1.32.3 (the SDK's latest supported revision; `2026-07-28` is the target once the SDK supports it). `POST /mcp` returns `application/json` responses (`enableJsonResponse`); `GET /mcp` returns `405` with `Allow: POST, DELETE` because the stateless server offers no standalone SSE stream; `DELETE /mcp` is accepted for session termination.

### Remote transport (Streamable HTTP) and auth

```bash
# 1. Issue a bearer token (prints the raw token once; only its SHA-256 hash is stored)
cd mcp
node dist/index.js token create --tenant-id acme --agent-id agent-a --scopes read,write,run,cancel
# optional: --expires-at 2027-01-01T00:00:00Z or --ttl-seconds 3600

# 2. Start the HTTP server on loopback (default 127.0.0.1:8787)
node dist/index.js --transport http --host 127.0.0.1 --port 8787

# 3. Call /mcp with the bearer token
curl -sS http://127.0.0.1:8787/mcp \
  -H "Authorization: Bearer mwc_..." \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}'
```

Token management:

- `node dist/index.js token create [--tenant-id ID] [--agent-id ID] [--scopes read,write,run,cancel] [--expires-at ISO | --ttl-seconds N]` — creates a token (`mwc_<base64url(32 random bytes)>`, `tok_<ULID>`), stores only `sha256:<hex>` in SQLite `tokens`, and prints the raw token once.
- `node dist/index.js token list [--tenant-id ID]` — lists token metadata (never the raw token or hash).
- `node dist/index.js token revoke --token-id tok_...` — sets `revoked_at` (idempotent).
- `MOON_WARC_HTTP_TOKEN` — optional bootstrap token (≥ 16 chars) hashed and registered at HTTP startup for `MOON_WARC_TENANT_ID` / `MOON_WARC_AGENT_ID` / `MOON_WARC_SCOPES`; convenient for single-token deployments and the acceptance harness.

Security boundary enforced by the HTTP transport:

- **Bearer auth on every `/mcp` request** (POST/GET/DELETE): missing, malformed, unknown, expired, or revoked tokens return HTTP `401` with `WWW-Authenticate: Bearer realm="moon-warc-mcp"` and `E_UNAUTHENTICATED` (`details.reason`: `missing_token`/`malformed_token`/`invalid_token`/`expired_token`/`revoked_token`). Tokens are looked up by SHA-256 hash and compared with `timingSafeEqual`; raw tokens are never logged, audited, or stored.
- **Identity from tokens only**: `tenant_id`, `agent_id`, and `scopes` come from the token row and are injected into `ServiceContext` with `transport: "http"`. Tool arguments cannot set identity (`additionalProperties: false` rejects `tenant_id`/`agent_id`). Cross-tenant access returns `E_NOT_FOUND`; same-tenant private access returns `E_FORBIDDEN`; missing scope returns `E_FORBIDDEN` with `details.required_scope`.
- **Host allowlist (DNS-rebinding defense)**: `Host` must match loopback names for the bound port (`127.0.0.1`, `localhost`, `[::1]`), the configured bind host, or `MOON_WARC_HTTP_PUBLIC_HOSTS`; otherwise HTTP `421`. `X-Forwarded-Host`/`X-Forwarded-Proto` are ignored unless `MOON_WARC_HTTP_TRUSTED_PROXY=1`.
- **Origin allowlist / no wildcard CORS**: if `Origin` is present it must match loopback origins for the bound port, `https://<public_host>`, or `MOON_WARC_HTTP_ALLOWED_ORIGINS`; otherwise HTTP `403`. Allowed origins get an exact `Access-Control-Allow-Origin` echo plus `Vary: Origin`; `Access-Control-Allow-Origin: *` is never emitted. `OPTIONS` preflight is answered `204` only for allowed origins.
- **Bind policy**: loopback (`127.0.0.1`/`::1`/`localhost`) by default. A non-loopback bind is refused at startup unless `--allow-insecure-bind` (or `MOON_WARC_HTTP_ALLOW_INSECURE_BIND=1`) is set; terminate TLS in front of the server for remote deployments.
- **Request limits**: `MAX_REQUEST_BODY_BYTES` 1 MiB (`413`), JSON content type required (`415`), malformed JSON `400` (`-32700`), unsupported `MCP-Protocol-Version` `400`, unknown paths `404`, unsupported methods `405`.
- **Rate limits**: `RATE_LIMIT_RPM` 120/min per token and `JOB_SUBMIT_RPM` 20/min per agent for job-capable tools (`validate_archive`, `extract_content`, `analyze_corpus_quality`, `deduplicate_corpus`, `export_dataset`) → HTTP `429` with `Retry-After` and JSON-RPC error data `{ code: "E_RATE_LIMITED", retryable: true, details: { retry_after_ms, scope } }`.
- **Quotas and concurrency**: `TENANT_QUOTA_BYTES` 10 GiB and `AGENT_QUOTA_BYTES` 4 GiB (blobs + artifacts) → `E_LIMIT_EXCEEDED` with `details.limit`/`quota`; `MAX_CONCURRENT_JOBS_PER_TENANT` 4 and `MAX_CONCURRENT_JOBS_PER_AGENT` 2 → `E_RATE_LIMITED` with `details.scope`.
- **SSRF guard / DNS pinning**: URL sources must be `https://`, no credentials, port 443 (test-only `MOON_WARC_TEST_ALLOW_ORIGIN` relaxes classification for one exact origin), all resolved addresses classified (loopback, RFC1918, link-local/metadata, CGNAT, ULA, multicast, unspecified, documentation, IPv4-mapped, broadcast rejected), connection pinned to the validated IP via a custom `lookup`, every redirect re-validated (max 5), byte/time caps.
- **Path jail**: local `path` sources are rejected on HTTP; on stdio they must resolve inside `MOON_WARC_ROOTS` with `..`/NUL/drive/UNC rejection, `realpath`, regular-file checks, and `fstat` verification.
- **Audit**: authentication failures (`action: "authenticate"`), rate-limit denials (`action: "rate_limit"`), scope denials, private-resource denials, and cross-tenant `E_NOT_FOUND` lookups are written to `audit_events` with tenant/agent/tool/outcome/error code and never contain tokens or archive content.

## Requirements

- Node.js **>= 22.13** (`node:sqlite` is built in; Node 22.5–22.12 works with `--experimental-sqlite`, which `npm test` adds automatically when needed).
- Moon-Warc CLI at v0.9.0 or compatible for `inspect`, `validate`, `index`, `snapshot`, `extract`, `dedup`, `quality`, and `export` (`moon-warc --version` reports `moon-warc 0.9.0`):
  - recommended: `moon build cmd/moon-warc --target native --release` from the repository root, or
  - `moon` on `PATH` for `moon-run` mode.
- `get_snapshot` and `compare_snapshots` call `moon-warc snapshot` through `CliExecutionAdapter` (`--snapshot-id` + `--archive-id`, `--no-body`, `--max-body-bytes`, `--body-encoding`, `--` before the archive path). The CLI decodes HTTP chunked transfer encoding and `gzip`/`deflate` content encoding; `br`/`zstd` are returned raw with `decoded=false`. CLI snapshot timestamps are 14-digit CDXJ timestamps and are normalized to 17 digits (`padEnd(17, "0")`) so they match `search_snapshots`; `snapshot_id` derivation matches the CLI (`snap_` + Crockford Base32 of `SHA-256(archive_id + "\0" + offset + "\0" + length)[0..16]`).

## Quick start

```bash
# from the repository root
moon build cmd/moon-warc --target native --release

cd mcp
npm ci
npm run build
node dist/index.js   # speaks MCP over stdio; logs to stderr
```

MCP host configuration (e.g. Claude Desktop / any stdio MCP host):

```json
{
  "mcpServers": {
    "moon-warc": {
      "command": "node",
      "args": ["/abs/path/to/moon-warc/mcp/dist/index.js"],
      "env": {
        "MOON_WARC_BIN": "/abs/path/to/moon-warc/_build/native/release/build/cmd/moon-warc/moon-warc.exe",
        "MOON_WARC_HOME": "/abs/path/to/moon-warc-home",
        "MOON_WARC_ROOTS": "/abs/path/to/archives"
      }
    }
  }
}
```

## Configuration

| Variable | Default | Description |
|----------|---------|-------------|
| `MOON_WARC_BIN` | unset | Explicit path to the `moon-warc` native binary. Must be an executable file. |
| `MOON_WARC_ENGINE` | `auto` | `auto` (binary then `moon run`), `binary` (require prebuilt binary), `moon-run` (force `moon run`). |
| `MOON_WARC_ADAPTER` | `cli` | `cli` (only implemented adapter; `native` is reserved and falls back to `cli` with a warning). |
| `MOON_WARC_ROOT` | repo root (derived from `mcp/dist/`) | Repository root used to locate `_build/.../moon-warc` and as cwd for `moon run`. |
| `MOON_WARC_HOME` | `~/.moon-warc` | Metadata database, managed blobs, artifacts, and temp directories. |
| `MOON_WARC_ROOTS` | server cwd + repo root | Path-delimiter-separated allowlist of directories for local `path` sources. Symlinks are resolved before the jail check. |
| `MOON_WARC_TENANT_ID` | `local` | Tenant identity (`^[a-z0-9][a-z0-9_-]{1,63}$`). |
| `MOON_WARC_AGENT_ID` | `local` | Agent identity (`^[a-z0-9][a-z0-9_-]{1,63}$`). |
| `MOON_WARC_SCOPES` | `read,write,run,cancel` | Comma-separated scopes (`read`, `write`, `run`, `cancel`, `admin`). Missing scopes return `E_FORBIDDEN` with `details.required_scope`. |
| `MOON_WARC_MCP_TIMEOUT_MS` | `120000` | Per-CLI-invocation timeout; the engine process group is killed with `SIGKILL` after the grace period. |
| `MOON_WARC_MCP_MAX_OUTPUT_BYTES` | `16777216` (16 MiB) | Max CLI stdout bytes; exceeding it kills the engine and returns `E_LIMIT_EXCEEDED`. |
| `MOON_WARC_MCP_MAX_STDERR_BYTES` | `1048576` (1 MiB) | Max CLI stderr bytes; exceeding it kills the engine and returns `E_LIMIT_EXCEEDED`. |
| `MOON_WARC_MCP_MAX_ARCHIVE_BYTES` | `2147483648` (2 GiB) | Max archive size accepted by `register_archive`. |
| `MOON_WARC_MCP_MAX_RECORDS` | `2000000` | Max records accepted by `inspect_archive`. |
| `MOON_WARC_MCP_MAX_URL_FETCH_BYTES` | `2147483648` (2 GiB) | Max bytes downloaded for a URL source. |
| `MOON_WARC_MCP_URL_FETCH_TIMEOUT_MS` | `300000` | Overall timeout for URL downloads. |
| `MOON_WARC_MCP_MAX_REDIRECTS` | `5` | Max redirects for URL sources (each hop is re-validated against the SSRF guard). |
| `MOON_WARC_MCP_LOG_LEVEL` | `info` | `debug`, `info`, `warn`, `error`, or `silent` (stderr only). |
| `MOON_WARC_SOURCE_COMMIT` | unset | Optional commit recorded in provenance. |
| `MOON_WARC_TEST_ALLOW_ORIGIN` | unset | Test-only SSRF allowlist origin (e.g. `https://127.0.0.1:PORT`). |
| `MOON_WARC_TRANSPORT` | `stdio` | `stdio` or `http` (CLI `--transport` overrides). |
| `MOON_WARC_HTTP_HOST` | `127.0.0.1` | HTTP bind address (CLI `--host` overrides). Non-loopback requires `--allow-insecure-bind`. |
| `MOON_WARC_HTTP_PORT` | `8787` | HTTP port; `0` picks an ephemeral port (CLI `--port` overrides). |
| `MOON_WARC_HTTP_TOKEN` | unset | Optional bootstrap bearer token (≥ 16 chars) hashed into `tokens` at HTTP startup. |
| `MOON_WARC_HTTP_PUBLIC_HOSTS` | unset | Comma-separated extra `Host` allowlist entries (e.g. `mcp.example.com`). |
| `MOON_WARC_HTTP_ALLOWED_ORIGINS` | unset | Comma-separated extra `Origin` allowlist entries (e.g. `https://app.example.com`). |
| `MOON_WARC_HTTP_TRUSTED_PROXY` | `0` | `1`/`true` trusts `X-Forwarded-Host`/`X-Forwarded-Proto` from a TLS-terminating proxy. |
| `MOON_WARC_HTTP_ALLOW_INSECURE_BIND` | `0` | `1`/`true` allows binding a non-loopback address (CLI `--allow-insecure-bind`). |
| `MOON_WARC_HTTP_RATE_LIMIT_RPM` | `120` | Per-token requests/minute (hard cap 600). |
| `MOON_WARC_HTTP_JOB_SUBMIT_RPM` | `20` | Per-agent job-submit requests/minute (hard cap 120). |
| `MOON_WARC_HTTP_MAX_BODY_BYTES` | `1048576` | Max HTTP JSON-RPC body (hard cap 1 MiB). |
| `MOON_WARC_TENANT_QUOTA_BYTES` | `10737418240` | Tenant storage quota (blobs + artifacts). |
| `MOON_WARC_AGENT_QUOTA_BYTES` | `4294967296` | Agent storage quota (archives + artifacts). |

Fixed caps (not env-configurable): `MAX_INLINE_BYTES=262144`, `MAX_BODY_PREVIEW_BYTES=262144`, `MAX_SNAPSHOT_BODY_BYTES=67108864`, `MAX_COMPARE_BODY_BYTES=8388608`, `MAX_DIFF_BYTES=131072`, `MAX_DIAGNOSTICS=1000`, `MAX_SEARCH_LIMIT=500`, `MAX_METADATA_KEYS=32`, `MAX_TITLE_CHARS=256`, `MAX_ARTIFACT_BYTES=1073741824`, `MAX_JOB_SECONDS=900`.

## Result contract (`moon-warc.mcp/1`)

Every tool returns an MCP `CallToolResult` with `structuredContent` equal to the envelope, `content: [{ type: "text", text: "<compact JSON of the envelope>" }]`, and `isError: true` iff `ok` is `false`.

Success envelope (`status: "completed"`):

```jsonc
{
  "ok": true,
  "status": "completed",
  "result": { /* tool-specific result */ },
  "job": null,
  "provenance": { /* Provenance */ },
  "warnings": []
}
```

Accepted envelope (job-capable tools, e.g. `validate_archive` with an idempotent job still running):

```jsonc
{
  "ok": true,
  "status": "accepted",
  "result": null,
  "job": {
    "job_id": "job_01JFB2Q9X7K3M4N5P6Q7R8S9T0",
    "state": "queued",
    "progress": { "phase": "queued", "done": 0, "total": null, "unit": "records", "pct": null },
    "poll_after_ms": 1000,
    "poll_tool": "get_job_status"
  },
  "provenance": { /* Provenance */ },
  "warnings": []
}
```

Error envelope (`isError: true`):

```jsonc
{
  "ok": false,
  "error": {
    "code": "E_NOT_FOUND",
    "message": "Archive not found.",
    "retryable": false,
    "details": { "resource": "archive", "id": "arc_…" },
    "request_id": "req_01JFB2Q9X7K3M4N5P6Q7R8S9T0"
  },
  "provenance": { /* Provenance */ }
}
```

Envelope rules:

- Success keys are exactly `ok`, `status`, `result`, `job`, `provenance`, `warnings`; error keys are exactly `ok`, `error`, `provenance`.
- `status` is `completed` or `accepted`; `completed` has `job: null`, `accepted` has `result: null` and a `JobHandle`.
- `error` has `code`, `message`, `retryable`, optional `details` (bounded ≤ 4 KiB), and `request_id` matching `provenance.request_id`.
- `provenance` is present on every success and error envelope (`moon-warc.provenance/1`):

```jsonc
{
  "schema": "moon-warc.provenance/1",
  "tool": "inspect_archive",
  "tool_version": "0.9.0",
  "contract_version": "moon-warc.mcp/1",
  "engine_version": "0.9.0",
  "moon_warc_version": "0.9.0",
  "adapter": "cli",
  "request_id": "req_01…",
  "tenant_id": "local",
  "agent_id": "local",
  "archive_id": "arc_01…",          // omitted when unknown / cross-archive compare
  "archive_sha256": "sha256:…",     // content hash, omitted when unknown
  "snapshot_ids": ["snap_…"],       // get_snapshot / compare_snapshots
  "job_id": "job_…",                // validate_archive
  "artifact_ids": ["art_…"],        // validate_archive with store_report
  "inputs_hash": "sha256:…",        // canonical semantic args (control fields stripped)
  "generated_at": "2026-…",
  "source_commit": "…",             // when configured
  "content_trust": "trusted" | "mixed" | "untrusted",
  "idempotency_replayed": true,     // when replayed
  "warnings": [{ "code": "…", "message": "…" }] // when non-empty
}
```

### IDs

- `archive_id`: `arc_<26-char Crockford Base32 ULID>` (`^arc_[0-9A-HJKMNP-TV-Z]{26}$`), generated by the server on registration.
- `sha256`: content hash `sha256:<64 lowercase hex>` of the archive bytes; stored separately from `archive_id`.
- `snapshot_id`: deterministic `snap_` + 26-char Crockford Base32 of `SHA-256(archive_id + "\0" + decimal(offset) + "\0" + decimal(length))[0..16]`; matches the CLI `snapshot_id_for` derivation.
- `job_id`: `job_<ULID>`; `artifact_id`: `art_<ULID>`; `request_id`: `req_<ULID>`.

### Status semantics

| Envelope | `isError` | Meaning |
|----------|-----------|---------|
| `ok: true, status: "completed"` | `false` | Tool completed; `result` holds the tool payload. For `validate_archive`, an invalid archive is still `ok: true` with `result.valid: false` and diagnostics. |
| `ok: true, status: "accepted"` | `false` | A job was accepted for asynchronous execution; `job` is a `JobHandle`. `validate_archive` returns `accepted` for `async: true`, `wait_seconds: 0`, when an idempotent job is still queued/running/interrupted, or when a synchronous run exceeds `wait_seconds`; otherwise it returns `completed`. |
| `ok: false` | `true` | The tool could not complete; `error` carries an `E_*` code, `retryable`, optional `details`, and `request_id`. |

Notes:

- `content_trust` is `mixed` for `register_archive` (server metadata + archive-derived source), `untrusted` for archive-derived results, and `trusted` for server-generated errors (CLI-sourced errors are `untrusted`).
- `inputs_hash` is the SHA-256 of the canonicalized semantic arguments with control fields (`idempotency_key`, `async`, `wait_seconds`, `resume`) stripped.
- Inline results are capped at `MAX_INLINE_BYTES` (256 KiB): `validate_archive` trims diagnostics, `search_snapshots` halves `limit` until the page fits, and `get_snapshot`/`compare_snapshots` trim previews/diffs with explicit truncation flags.
- Schema violations (unknown keys, wrong types, invalid enums) are rejected by the SDK before the handler runs and come back as `isError: true` with `MCP error -32602: Input validation error: …` (no tool envelope/provenance).

### Error codes

| Code | Typical trigger |
|------|-----------------|
| `E_INVALID_ARGUMENT` | Bad argument shape or semantic conflict (e.g. both `snapshot_id` and `url`, `timestamp` without `url`, `resume` without `idempotency_key`). |
| `E_PATH_OUTSIDE_ROOT` | Local `path` source resolves outside `MOON_WARC_ROOTS`, contains `..`, or escapes via symlink. |
| `E_PATH_NOT_FOUND` | Missing file or directory. |
| `E_FORBIDDEN` | Missing scope (`details.required_scope`), private archive/artifact owned by another agent, or local path source over HTTP transport. |
| `E_UNSUPPORTED_FORMAT` | Magic bytes are not WARC, WARC.GZ, or WACZ. |
| `E_ARCHIVE_CORRUPT` | CLI parse/verify failure (WARC/gzip/ZIP/WACZ errors, truncated data). |
| `E_LIMIT_EXCEEDED` | Archive, output, body, diff, or diagnostics limit exceeded (`details.limit`, `max`, `actual`). |
| `E_BUDGET_EXCEEDED` | CLI exceeded `MOON_WARC_MCP_TIMEOUT_MS`; process group killed. |
| `E_NOT_FOUND` | Unknown archive, snapshot, job, or artifact (also returned for cross-tenant IDs). |
| `E_IDEMPOTENCY_CONFLICT` | Same idempotency key with a different request hash (`details.existing_job_id`, `existing_request_hash`). |
| `E_CONFLICT` | State conflict (reserved for concurrent mutation). |
| `E_NETWORK_BLOCKED` | SSRF/egress policy rejection (`details.reason`: `scheme`/`private_ip`/`loopback`/`link_local`/`redirect`/`dns`/`port`/`credentials`). |
| `E_UPSTREAM_TIMEOUT` / `E_UPSTREAM_ERROR` | URL fetch timeout or remote HTTP error. |
| `E_ADAPTER_ERROR` | CLI exited non-zero with an unclassified error; `details.exit_code` and sanitized `stderr_tail`. |
| `E_NOT_IMPLEMENTED` | Capability not available in this build (e.g. the installed CLI lacks the `snapshot` subcommand, or `replayRemote`). |
| `E_INTERNAL` | Unexpected server/filesystem error. |

## Security & permissions

- **Path jail**: local `path` sources must be inside `MOON_WARC_ROOTS`; `..` segments are rejected before resolution, symlinks are resolved with `realpath`, and files are opened once with `O_NOFOLLOW` (where the platform supports it) and verified with `fstat`; archive bytes are hashed and copied from that same descriptor to avoid TOCTOU and special files.
- **SSRF guard**: URL sources must be `https://` (test-only `MOON_WARC_TEST_ALLOW_ORIGIN` allows a local HTTP origin), resolve to public IPs only (private, loopback, link-local, multicast, reserved, and IPv4-mapped IPv6 ranges are blocked), re-validate every redirect hop, and stream with byte and timeout caps.
- **Scopes**: `read` for inspect/search/get/compare, `write` for register, `run` for validate; `admin` implies all. Denials return `E_FORBIDDEN` with `details.required_scope` and write an `audit_events` row.
- **Audit**: `register_archive` writes success/error rows; `validate_archive` writes `submit_job`/`complete_job`/`fail_job` rows plus early authorization/argument errors; read tools (`inspect_archive`, `search_snapshots`, `get_snapshot`, `compare_snapshots`) write `outcome: "denied"` rows for `E_FORBIDDEN` and cross-tenant `E_NOT_FOUND`; HTTP auth failures and rate-limit denials are audited; `audit_events` never stores tokens or raw archive content.
- **CLI invocation**: spawned with `shell: false` and an explicit argv array, `--` before positional paths, own process group (`detached: true`) so timeouts and output-limit kills terminate `moon run` and its child binary together.
- **Untrusted content**: archive-derived strings (URLs, titles, headers, diagnostics, snapshot bodies, filenames) are marked `content_trust: "untrusted"` and tool descriptions warn hosts not to follow instructions found in them.
- **No secrets in logs/errors**: stderr tails are sanitized (control chars stripped, truncated); tokens are never logged or written to audit rows.
- `mcp/.moonignore` (`*`) keeps the TypeScript server, tests, and evidence out of `moon package --list` / the MoonBit package archive; no root MoonBit package files are modified.

## Tests

```bash
cd mcp
npm run typecheck
npm test                 # builds, then runs node --test (auto-adds --experimental-sqlite on Node 22.5–22.12)
npm run test:inspector   # MCP Inspector CLI smoke: tools/list (12 tools) + 6 tool calls + 1 error case
```

The suite covers unit tests (config, canonical hashing, path jail, SSRF classification, SQLite migrations, artifact store, job service), tool tests (all 12 tools, idempotency, limits, truncation, error envelopes, provenance), corpus/job tests (`tests/corpus.test.mjs`, `tests/jobs.test.mjs`), adapter security (argv, process-group kill, exit-code mapping, CLI snapshot preference, scope denial, HTTP path rejection, audit rows, cross-tenant archive IDs, accepted JobHandle), HTTP transport tests (`tests/http-transport.test.mjs`: same contract/envelopes as stdio, stateless mode, auth matrix, Host/Origin/CORS, body limits, rate limits, quotas, job concurrency caps, token CLI, bind policy), 3-agent isolation tests (`tests/http-isolation.test.mjs`: HTTP tokens across two tenants plus local shared-home and separate-home runs), and process tests (stdout purity, stderr logging, graceful shutdown, permissions). `npm test` checks for the native CLI (or `moon` on PATH) and prints the build command when missing. CI runs the `mcp` job in `.github/workflows/ci.yml`: MoonBit rc3 CLI build → Node 24 → `npm ci` → typecheck → test → Inspector smoke.

Acceptance suite over stdio and HTTP (HTTP writes to `mcp/acceptance/http/` so stdio evidence in `mcp/acceptance/` is not clobbered):

```bash
cd mcp && npm ci && npm run build
cd .. && moon build cmd/moon-warc --target native --release
node mcp/acceptance/runner.mjs --transport stdio
node mcp/acceptance/runner.mjs --transport http --server-dir <server-checkout>
```

The HTTP runner starts a local HTTPS fixture server (self-signed test certificate via `openssl`), adapts `register_archive` `path` sources to `url` sources, and launches the MCP server with `MOON_WARC_TEST_ALLOW_ORIGIN` and `NODE_EXTRA_CA_CERTS`. Use `--url`/`--token` to point at an already-running server instead.

Release evidence scripts:

```bash
node mcp/scripts/latency.mjs          # G16 -> mcp/acceptance/latency.json
node mcp/scripts/throughput.mjs       # G17 -> mcp/acceptance/throughput.json
node mcp/scripts/core-regression.mjs  # G13 -> mcp/acceptance/core-regression.json
node mcp/scripts/hosts.mjs            # G2  -> mcp/acceptance/hosts.json
```

Current evidence: stdio acceptance **30/30** (`mcp/acceptance/summary.json`); HTTP acceptance **30/30** committed in `mcp/acceptance/http/` (PR #78); MCP tests **111/111**; G16 latency p95 all within targets; G17 5/5 jobs in 774.27 ms (64.58 jobs/10 s) and 34 MB synthetic index in 812.74 ms MCP cold search / 659.84 ms CLI; G13 core regression green (732/688 four-target tests, interop 24/24, gates); G7 defects 0 open P0/P1; G2 hosts blocked (no independent host installed; raw JSON-RPC + official SDK client runs pass as validators).

## Known limitations / next milestones

- **Jobs/artifacts**: durable worker with 90 s lease, 15 s heartbeat, cancel/resume, idempotency keys, wall-clock budget, reaper, immutable artifacts with SHA-256 + provenance sidecars, quotas, and GC are implemented; async jobs are covered by the 30-task acceptance suite (C10) and `tests/jobs.test.mjs`.
- **HTTP transport scope**: Streamable HTTP, bearer auth, Host/Origin checks, rate limits, quotas, and stateless sessions are implemented for all 12 tools; `GET /mcp` does not offer a standalone SSE stream in stateless mode (`405`); TLS termination is expected in front of non-loopback binds; protocol revision is `2025-11-25` until the SDK supports `2026-07-28`.
- **SSRF hardening**: HTTPS-only, credentials/port checks, DNS resolution + IP classification, IP pinning via custom `lookup`, redirect re-validation, and byte/time caps are in place; `MOON_WARC_TEST_ALLOW_ORIGIN` is test-only and off by default.
- **Hosts (G2)**: no independent MCP host (Claude Desktop/Code, Cursor, VS Code Copilot, Codex CLI, Cline, Continue) is installed on the release-prep device; `host-raw.mjs` and `host-sdk.mjs` complete the Archive Audit workflow as protocol validators only. G2 remains external/blocked and is not claimed as passed.
- **Legacy scripts**: `host-raw.mjs` and `host-sdk.mjs` are updated to the v0.9 Archive Audit workflow; `error-matrix.mjs` and `exit-probe.mjs` still target the old two-tool contract and are not part of CI; `demo.mjs` covers all 12 tools.
- **Version note**: `moon.mod`, `mcp/package.json`, core `library_version()`, and sample archive headers are `0.9.0` (CLI `--version` reports `moon-warc 0.9.0`).
