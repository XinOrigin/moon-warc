# Moon-Warc MCP Server (v0.9 Week 2 Engine Skeleton)

A TypeScript [Model Context Protocol](https://modelcontextprotocol.io) server (official `@modelcontextprotocol/sdk` 1.32.3) that exposes the Moon-Warc archive engine over **stdio**. The MoonBit core stays pure MoonBit; the server owns the MCP contract, SQLite metadata, content-addressed archive blobs, artifacts, jobs, and provenance, and calls the `moon-warc` CLI through `CliExecutionAdapter`.

This milestone ships the six v0.9 tools defined in `docs/mcp/tools.md`:

| Tool | Scope | Purpose |
|------|-------|---------|
| `register_archive` | `write` | Register a local `.warc` / `.warc.gz` / `.wacz` (stdio only, inside configured roots) or an HTTPS URL as an immutable archive. Streams bytes, computes `sha256:<hex>`, detects format, stores a managed blob, and returns a server-generated `archive_id` (`arc_<ULID>`). |
| `inspect_archive` | `read` | Summarize a registered archive: format, size, record count, WARC-Type distribution, offsets, WACZ container metadata. |
| `validate_archive` | `run` | Validate ISO 28500 WARC 1.0/1.1 (plus WARC/0.17) in `strict` or `compat` mode and verify WACZ 1.1.1 containers. Supports `idempotency_key`, `async`, `wait_seconds`, `resume`, and optional `validation_report` artifact storage. |
| `search_snapshots` | `read` | Search indexed snapshots by URL, URL/SURT prefix, URL substring, timestamp range, MIME, HTTP status, record type. Builds the snapshot index lazily via `moon-warc index`; deterministic `snapshot_id` values and keyset pagination. |
| `get_snapshot` | `read` | Fetch one snapshot's metadata and a bounded body preview by `snapshot_id` or `url` (+ optional `timestamp`; omitted means latest). Decodes chunked transfer encoding and gzip/deflate content encoding; `br`/`zstd` are returned raw with `decoded=false`. |
| `compare_snapshots` | `read` | Compare two snapshots (same or different archives): metadata diff, byte equality, token Jaccard similarity, bounded unified diff preview with a bounded Myers diff and linear fallback. Synchronous; no job or artifact. |

## Architecture

```mermaid
flowchart LR
  Host["MCP Host / Agent<br/>(Inspector, SDK client, raw JSON-RPC)"] -- "JSON-RPC 2.0 over stdio" --> Server["moon-warc-mcp<br/>(TypeScript, @modelcontextprotocol/sdk)"]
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
- **Same contract for local and remote**: `Engine` + tool handlers are transport-agnostic; HTTP transport, auth, and multi-tenant tokens are Week 5.

## Requirements

- Node.js **>= 22.13** (`node:sqlite` is built in; Node 22.5–22.12 works with `--experimental-sqlite`, which `npm test` adds automatically when needed).
- Moon-Warc CLI at v0.8.8 (`309858d`) or compatible for `inspect`, `validate`, and `index`:
  - recommended: `moon build cmd/moon-warc --target native --release` from the repository root, or
  - `moon` on `PATH` for `moon-run` mode.
- The CLI `snapshot` subcommand is not present in v0.8.8. `get_snapshot` and `compare_snapshots` first call `moon-warc snapshot` and, when the CLI reports an unknown command, fall back to the Engine's built-in extractor (WARC/WARC.GZ/WACZ, chunked, gzip/deflate; `br`/`zstd` returned raw). The adapter already matches the v0.9 CLI contract (`--snapshot-id` + `--archive-id`, `--no-body`, `--max-body-bytes`, `--body-encoding`, `--`), and `snapshot_id` derivation matches the CLI (`snap_` + Crockford Base32 of `SHA-256(archive_id + "\0" + offset + "\0" + length)[0..16]`). The fallback bounds record reads and decompression by `MAX_SNAPSHOT_BODY_BYTES`/`MAX_COMPARE_BODY_BYTES` plus record overhead, and is temporary until the v0.9 CLI subcommands land.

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
| `MOON_WARC_TEST_ALLOW_ORIGIN` | unset | Test-only SSRF allowlist origin (e.g. `http://127.0.0.1:PORT`). |

Fixed caps (not env-configurable in Week 2): `MAX_INLINE_BYTES=262144`, `MAX_BODY_PREVIEW_BYTES=262144`, `MAX_SNAPSHOT_BODY_BYTES=67108864`, `MAX_COMPARE_BODY_BYTES=8388608`, `MAX_DIFF_BYTES=131072`, `MAX_DIAGNOSTICS=1000`, `MAX_SEARCH_LIMIT=500`, `MAX_METADATA_KEYS=32`, `MAX_TITLE_CHARS=256`, `MAX_ARTIFACT_BYTES=1073741824`, `MAX_JOB_SECONDS=900`.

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
  "moon_warc_version": "0.8.8",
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
| `E_NOT_IMPLEMENTED` | Capability not available in this build (e.g. CLI lacks `snapshot` and the fallback cannot handle the archive, or `replayRemote`). |
| `E_INTERNAL` | Unexpected server/filesystem error. |

## Security & permissions

- **Path jail**: local `path` sources must be inside `MOON_WARC_ROOTS`; `..` segments are rejected before resolution, symlinks are resolved with `realpath`, and files are opened with `O_NOFOLLOW`-style checks and `fstat` verification to avoid TOCTOU and special files.
- **SSRF guard**: URL sources must be `https://` (test-only `MOON_WARC_TEST_ALLOW_ORIGIN` allows a local HTTP origin), resolve to public IPs only (private, loopback, link-local, multicast, reserved, and IPv4-mapped IPv6 ranges are blocked), re-validate every redirect hop, and stream with byte and timeout caps.
- **Scopes**: `read` for inspect/search/get/compare, `write` for register, `run` for validate; `admin` implies all. Denials return `E_FORBIDDEN` with `details.required_scope` and write an `audit_events` row.
- **Audit**: `register_archive` writes success/error rows; `validate_archive` writes `submit_job`/`complete_job`/`fail_job` rows plus early authorization/argument denials; read tools (`inspect_archive`, `search_snapshots`, `get_snapshot`, `compare_snapshots`) write `outcome: "denied"` rows for `E_FORBIDDEN`; `audit_events` never stores tokens or raw archive content.
- **CLI invocation**: spawned with `shell: false` and an explicit argv array, `--` before positional paths, own process group (`detached: true`) so timeouts and output-limit kills terminate `moon run` and its child binary together.
- **Untrusted content**: archive-derived strings (URLs, titles, headers, diagnostics, snapshot bodies, filenames) are marked `content_trust: "untrusted"` and tool descriptions warn hosts not to follow instructions found in them.
- **No secrets in logs/errors**: stderr tails are sanitized (control chars stripped, truncated); tokens are never logged or written to audit rows.
- `mcp/.moonignore` (`*`) keeps the TypeScript server, tests, and evidence out of `moon package --list` / the MoonBit package archive; no root MoonBit package files are modified.

## Tests

```bash
cd mcp
npm run typecheck
npm test                 # builds, then runs node --test (auto-adds --experimental-sqlite on Node 22.5–22.12)
npm run test:inspector   # MCP Inspector CLI smoke: tools/list + 6 tool calls + 1 error case
```

The suite covers unit tests (config, canonical hashing, path jail, SSRF classification, SQLite migrations, artifact store, job service), tool tests (register/inspect/validate/search/get/compare, idempotency, limits, truncation, error envelopes, provenance), adapter security (argv, process-group kill, exit-code mapping, CLI snapshot preference, scope denial, HTTP path rejection, audit rows, cross-tenant archive IDs, accepted JobHandle), and process tests (stdout purity, stderr logging, graceful shutdown, permissions). `npm test` checks for the native CLI (or `moon` on PATH) and prints the build command when missing. CI runs the `mcp` job in `.github/workflows/ci.yml`: MoonBit rc3 CLI build → Node 24 → `npm ci` → typecheck → test → Inspector smoke.

## Known limitations / next milestones

- **CLI `snapshot` subcommand**: absent in v0.8.8; `get_snapshot`/`compare_snapshots` use the Engine fallback extractor until the v0.9 CLI lands. The adapter already passes `--snapshot-id` + `--archive-id`, `--no-body`, `--max-body-bytes`, and `--body-encoding`, and `snapshot_id` derivation matches the CLI, so the CLI path works unchanged once available.
- **Async jobs / leases / cancel / resume**: `validate_archive` returns `accepted` for `async: true`/`wait_seconds: 0` and reuses `failed`/`cancelled`/`interrupted` jobs on `resume: true`; synchronous execution still runs in-process, and `cancel_job`/`get_job_status` plus background workers are Week 3.
- **HTTP transport / auth / tokens**: stdio only; `register_archive` rejects local `path` sources when `transport === "http"` in preparation for Week 5.
- **SSRF hardening**: baseline DNS/IP validation and redirect re-checks are in place; proxy/DNS-rebinding hardening and full threat-model coverage are Week 5.
- **Legacy scripts**: `mcp/scripts/{error-matrix,host-raw,host-sdk,exit-probe}.mjs` still target the P0 two-tool contract and are not part of CI; `demo.mjs` is updated for the v0.9 envelope.
