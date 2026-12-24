# Moon-Warc MCP Server (P0 Foundation Spike)

A TypeScript [Model Context Protocol](https://modelcontextprotocol.io) server (official `@modelcontextprotocol/sdk` 1.32.3) that exposes the Moon-Warc archive engine over **stdio**. It is the first execution adapter for the MCP-first plan: the MoonBit core stays pure MoonBit, and the existing `moon-warc` CLI is the engine behind the tools.

This spike ships two read-only tools:

| Tool | Purpose | CLI call |
|------|---------|----------|
| `inspect_archive` | Summarize a single `.warc`, `.warc.gz`, or `.wacz` file | `moon-warc inspect <path> --json` |
| `validate_archive` | Validate ISO 28500 / WACZ 1.1.1 conformance (`mode: strict \| compat`) | `moon-warc validate <path> --json --strict\|--compat` |

Both return a structured result with `status`, `data`, `artifacts`, `warnings`, `errors`, and `provenance` (`engine_version`, `archive_id`, command, exit code, timings, client/protocol info).

## Architecture

```mermaid
flowchart LR
  Host["MCP Host / Agent<br/>(Inspector, SDK client, raw JSON-RPC)"] -- "JSON-RPC 2.0 over stdio" --> Server["moon-warc-mcp<br/>(TypeScript, @modelcontextprotocol/sdk)"]
  Server -- "spawn (shell: false)<br/>inspect/validate --json" --> Engine["moon-warc CLI<br/>(native binary or moon run)"]
  Engine --> Archive["Archive file<br/>.warc / .warc.gz / .wacz"]
  Server -. "logs only" .-> Stderr["stderr"]
```

- **stdout is protocol-only**: the server writes JSON-RPC frames to stdout and logs exclusively to stderr. `console.log/info/debug/warn` are redirected to stderr as a safety net.
- **Engine adapter**: the server resolves the CLI in this order:
  1. `MOON_WARC_BIN` (explicit path to a prebuilt native binary),
  2. auto-detected native binary under `<repo>/_build/native/{release,debug}/build/cmd/moon-warc/moon-warc[.exe]`,
  3. `moon run cmd/moon-warc --target native -- ...` (requires `moon` on `PATH`; `MOON_WARC_ENGINE=moon-run` forces this mode).
- **Same contract for local and remote**: `Engine` + tool handlers are transport-agnostic; a future Streamable HTTP transport can reuse them unchanged.

## Requirements

- Node.js >= 20 (verified on Node 22.12.0; `npm` required for install/build).
- Moon-Warc CLI at v0.8.8 (`309858d`) or compatible:
  - recommended: `moon build cmd/moon-warc --target native --release` from the repository root, or
  - `moon` on `PATH` for `moon-run` mode.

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
        "MOON_WARC_BIN": "/abs/path/to/moon-warc/_build/native/release/build/cmd/moon-warc/moon-warc.exe"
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
| `MOON_WARC_ROOT` | repo root (derived from `mcp/dist/`) | Repository root used to locate `_build/.../moon-warc` and as cwd for `moon run`. |
| `MOON_WARC_MCP_TIMEOUT_MS` | `30000` | Per-CLI-invocation timeout; the engine process group is killed with `SIGKILL` on expiry. |
| `MOON_WARC_MCP_MAX_OUTPUT_BYTES` | `4194304` (4 MiB) | Max CLI stdout bytes; exceeding it kills the engine and returns `OUTPUT_TOO_LARGE`. |
| `MOON_WARC_MCP_MAX_STDERR_BYTES` | `1048576` (1 MiB) | Max CLI stderr bytes; exceeding it kills the engine and returns `OUTPUT_TOO_LARGE`. |
| `MOON_WARC_MCP_LOG_LEVEL` | `info` | `debug`, `info`, `warn`, `error`, or `silent` (stderr only). |

Relative `path` arguments resolve against the MCP server process working directory; a leading `~` is expanded to the user home directory.

## Tools

### `inspect_archive`

Input schema (strict, `additionalProperties: false`):

```json
{
  "type": "object",
  "properties": {
    "path": {
      "type": "string",
      "minLength": 1,
      "maxLength": 4096,
      "description": "Path to a single .warc, .warc.gz, or .wacz file. Absolute, or relative to the MCP server working directory; a leading ~ is expanded."
    }
  },
  "required": ["path"],
  "additionalProperties": false
}
```

### `validate_archive`

Input schema (strict, `additionalProperties: false`):

```json
{
  "type": "object",
  "properties": {
    "path": { "type": "string", "minLength": 1, "maxLength": 4096 },
    "mode": { "type": "string", "enum": ["strict", "compat"] }
  },
  "required": ["path"],
  "additionalProperties": false
}
```

`mode` defaults to `strict` (`--strict`); `compat` maps to `--compat` and downgrades known producer quirks (raw-chunked payload digest, truncated archive prefix) to warnings.

### Result contract

Both tools declare the same `outputSchema` and return it as `structuredContent` (plus a pretty-printed JSON `content[0].text`):

```jsonc
{
  "status": "ok" | "valid" | "invalid" | "error",
  "tool": "inspect_archive" | "validate_archive",
  "data": { /* parsed CLI --json output, or null on error */ },
  "artifacts": [
    {
      "kind": "archive",
      "path": "/abs/path/archive.wacz",
      "format": "wacz",
      "size_bytes": 56113,
      "sha256": "94ae42…",
      "archive_id": "sha256:94ae42…"
    }
  ],
  "warnings": [
    { "code": "TRUNCATED_ARCHIVE", "message": "…", "record_index": -1, "offset": 765, "source": "cli" }
  ],
  "errors": [
    { "code": "FILE_NOT_FOUND", "message": "…", "hint": "…", "source": "mcp" }
  ],
  "provenance": {
    "engine": "moon-warc",
    "engine_version": "0.8.8",
    "engine_mode": "binary" | "moon-run" | "unknown",
    "command": ["/abs/…/moon-warc.exe", "inspect", "/abs/…/archive.wacz", "--json"],
    "cwd": "/abs/repo-root",
    "exit_code": 0,
    "signal": null,
    "duration_ms": 11,
    "cli_duration_ms": 4,
    "started_at": "2026-12-24T15:56:26.017Z",
    "finished_at": "2026-12-24T15:56:26.028Z",
    "archive_id": "sha256:94ae42…",
    "archive_path": "/abs/…/archive.wacz",
    "archive_sha256": "94ae42…",
    "archive_size_bytes": 56113,
    "server_version": "0.1.0",
    "client_name": "moon-warc-demo-agent",
    "client_version": "0.1.0",
    "protocol_version": "2025-11-25",
    "request_id": "2"
  }
}
```

Status semantics:

| `status` | `isError` | Meaning |
|----------|-----------|---------|
| `ok` | `false` | `inspect_archive` succeeded; `data` holds the CLI summary. |
| `valid` | `false` | `validate_archive` ran and the archive is valid (`data.valid === true`). |
| `invalid` | `false` | `validate_archive` ran and the archive is invalid; `errors` and `data.diagnostics` explain why. This is a completed validation verdict, not a tool failure. |
| `error` | `true` | The tool could not complete (bad path, permission, timeout, output limit, engine failure, invalid CLI output, schema validation). |

`archive_id` is content-addressed: `sha256:<hex>` of the archive bytes, computed by the server before invoking the CLI.

### Error codes

| Code | Source | Trigger |
|------|--------|---------|
| `INVALID_ARGUMENT` | `mcp` | Empty path, NUL byte, invalid path shape. |
| `FILE_NOT_FOUND` | `mcp` / `cli` | `stat`/open `ENOENT`/`ENOTDIR`, or CLI exit 2 with "No such file". |
| `PERMISSION_DENIED` | `mcp` / `cli` | `EACCES`/`EPERM` while statting, hashing, or reading the archive. |
| `IS_DIRECTORY` | `mcp` | Path is a directory (directory batch mode is not exposed). |
| `NOT_A_FILE` | `mcp` | Path is a FIFO/socket/device, not a regular file. |
| `NOT_AN_ARCHIVE` | `cli` | CLI exit 1 with "unrecognized archive format". |
| `CORRUPT_ARCHIVE` | `cli` | CLI parse/verify failure (WARC/gzip/ZIP/WACZ errors, truncated data). |
| `ARCHIVE_INVALID` | `cli` | `validate_archive` reported `valid:false` without a more specific classification. |
| `CLI_NONZERO_EXIT` | `cli` | Any other non-zero CLI exit or signal termination. |
| `CLI_TIMEOUT` | `mcp` | CLI exceeded `MOON_WARC_MCP_TIMEOUT_MS`; process group killed with `SIGKILL`. |
| `OUTPUT_TOO_LARGE` | `mcp` | CLI stdout/stderr exceeded the configured byte limit; process group killed. |
| `ENGINE_UNAVAILABLE` | `mcp` | No executable engine (`MOON_WARC_BIN` invalid, no binary, no `moon`), or spawn failed. |
| `INVALID_CLI_OUTPUT` | `mcp` | CLI exited 0 (or validate exit 1) without the expected JSON object. |
| `INTERNAL_ERROR` | `mcp` | Unexpected filesystem error. |

Schema violations (unknown keys, wrong types, invalid `mode`) are rejected by the SDK before the handler runs and come back as `isError: true` with `MCP error -32602: Input validation error: …`.

## stdout / stderr / process behavior

- **stdout**: only MCP JSON-RPC messages (newline-delimited). No logs, no build output, no child stdout (child stdout is captured by pipes).
- **stderr**: structured log lines `[moon-warc-mcp] LEVEL message key=value` (startup config, engine resolution, each CLI invocation, shutdown).
- **Exit behavior**:
  - client closes stdin → graceful shutdown, exit code `0`;
  - `SIGTERM` / `SIGINT` / `SIGHUP` → graceful shutdown (kills any active engine process group), exit code `0`;
  - uncaught exception / unhandled rejection → logged to stderr, exit code `1`.
- **Engine wrapper noise**: if `moon run` prints non-JSON lines before the JSON payload, the server parses the last JSON object line and adds a `CLI_STDOUT_NOISE` warning instead of failing.

## Security & permissions

- Tools are annotated `readOnlyHint: true`, `destructiveHint: false`, `idempotentHint: true`, `openWorldHint: false`.
- The engine is spawned with `shell: false` and an explicit argv array (no shell interpolation).
- The server reads the archive twice: once to compute SHA-256 (`archive_id`), once inside the CLI. It never writes to the archive or the repository.
- Symlinks are followed; paths are resolved to absolute paths and recorded in provenance.
- On POSIX, the engine is spawned in its own process group (`detached: true`) so timeouts and output-limit kills terminate `moon run` and its child binary together.
- `mcp/.moonignore` (`*`) keeps the TypeScript server, tests, and evidence out of `moon package --list` / the MoonBit package archive; no root MoonBit package files are modified.

## Testing

```bash
cd mcp
npm ci
npm run build
npm test                 # 27 tests: tools, schemas, errors, timeout, output limit, permissions, process exit, moon-run
npm run test:inspector   # MCP Inspector 2.20.0 CLI: tools/list + 3 calls + 1 error case
```

Additional evidence scripts (write to `docs/evidence/`):

```bash
node scripts/host-sdk.mjs --out docs/evidence/sdk-host-session.json     # Host 2: official SDK client
node scripts/host-raw.mjs --out docs/evidence/raw-host-session.json     # Host 3: raw JSON-RPC client (no SDK)
node scripts/demo.mjs --out docs/evidence/demo-report.md                # final traceable WACZ report
node scripts/error-matrix.mjs --out docs/evidence/error-matrix.json     # error handling matrix
node scripts/permission-probe.mjs > docs/evidence/permissions-nobody.json  # EACCES as nobody (root + setpriv)
node scripts/exit-probe.mjs --out docs/evidence/exit-behavior.json      # stdin close / SIGTERM / SIGINT
```

Hosts verified in this spike:

1. **MCP Inspector 2.20.0 CLI** (`npx @modelcontextprotocol/inspector@2.20.0 --cli node dist/index.js …`) — `tools/list`, `inspect_archive` (WACZ + WARC), `validate_archive` (WACZ), missing-file error case (Inspector exit 5 / `tool_is_error`).
2. **Official SDK client** (`@modelcontextprotocol/sdk` 1.32.3 `Client` + `StdioClientTransport`) — session in `docs/evidence/sdk-host-session.json`.
3. **Independent raw JSON-RPC stdio client** (no SDK, hand-written JSON-RPC 2.0) — session in `docs/evidence/raw-host-session.json`.

Evidence captured in this worktree lives under [`docs/evidence/`](docs/evidence/). The committed evidence snapshots were captured against the v0.8.7 baseline (`4828466`, 56,115 B sample); the tests and examples above are updated for v0.8.8 (`309858d`, 56,113 B sample) — re-run the evidence scripts to refresh the snapshots:

| File | Content |
|------|---------|
| `inspector-tools-list.json` | Inspector `tools/list` output (strict input schemas, output schemas) |
| `inspector-inspect-wacz.json`, `inspector-validate-wacz.json`, `inspector-inspect-warc.json` | Inspector tool call results on real samples |
| `inspector-error-missing.json` | Inspector error case (`isError: true`, `FILE_NOT_FOUND`) |
| `sdk-host-session.json` | Official SDK host session (WACZ + WARC, inspect + validate) |
| `raw-host-session.json` | Raw JSON-RPC host session (same calls, protocol-level proof) |
| `demo-report.md` | Final traceable report for `docs/sample-timemachine.wacz` |
| `error-matrix.json` | 17 error/edge cases with codes, exit codes, warnings |
| `permissions-nobody.json` | Permission tests running the server as `nobody` (uid 65534) |
| `exit-behavior.json` | stdin close / SIGTERM / SIGINT exit codes and stdout purity |
| `test-run.tap.log` | Full `node --test` output (27/27 pass) |

## Limitations (spike scope)

- **stdio only**: remote Streamable HTTP transport, auth, and multi-tenancy are intentionally out of scope; `Engine` and tool handlers are transport-agnostic so they can be reused.
- **Single-file tools**: directory batch mode is not exposed; passing a directory returns `IS_DIRECTORY`.
- **Full-file hashing**: `archive_id` requires reading the whole archive once before the CLI runs; multi-GB archives will pay that cost (streaming hash is already O(1) memory, but not overlapped with the CLI).
- **No caching / progress / cancellation**: every call spawns the CLI; MCP progress notifications and request cancellation are not wired (timeout is env-configured).
- **Loose CLI JSON parsing**: the adapter parses the CLI's `--json` payload without a versioned schema; a future CLI contract version field would make drift explicit.
- **Schema portability warnings**: Inspector `--strict` reports 0 errors and 22 warnings across 2 tools (nullable `type: ["string","null"]` arrays in the output schema); these are legal JSON Schema but less portable to single-type dialects.
- **Platform coverage**: verified on Linux x86_64; Windows process-group kill falls back to `child.kill()`, and macOS was not exercised in this spike.
- **No CI job in this PR**: the PR only adds `mcp/` files so the existing 4/4 CI checks stay untouched. A follow-up job can run `npm ci && npm run build && npm test` with Node 22 and a prebuilt `moon-warc` binary.

## Next steps

1. **Remote transport**: add Streamable HTTP (`@modelcontextprotocol/sdk/server/streamableHttp.js`) reusing the same `Engine` + tool contract; add auth and per-tenant limits.
2. **More tools**: `verify_wacz`, `index_archive`, `pack_wacz`, `clean_corpus`, `replay_remote_wacz` — each mapping to an existing CLI subcommand with the same result envelope.
3. **Contract hardening**: version the CLI `--json` payload, add JSON Schema validation for `data`, and surface CLI contract mismatches as `INVALID_CLI_OUTPUT`.
4. **Performance**: overlap hashing with CLI execution or cache `archive_id` by `(path, size, mtime)`; add result caching for repeated inspect/validate calls.
5. **CI**: add a `mcp-server` job (Node 22, `npm ci`, `npm run build`, `npm test`, Inspector CLI smoke) without renaming existing jobs.
6. **Windows/macOS verification** and MCP Inspector UI walkthrough (web mode) for interactive demos.
