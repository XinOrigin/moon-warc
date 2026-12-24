# Moon-Warc MCP Traceable Archive Report

- Generated: 2026-12-24T15:58:58.142Z
- Archive: `/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz`
- Archive ID: `sha256:9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5`
- SHA-256: `9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5`
- Size: 56115 bytes
- Verdict: **PASS** — inspect_archive status `ok`, validate_archive status `valid` (mode `strict`).

## 1. Agent ↔ MCP session

- Host / client: `moon-warc-demo-agent` 0.1.0 (official `@modelcontextprotocol/sdk` client over stdio)
- Server: `moon-warc-mcp` 0.1.0
- Protocol version: `2025-11-25`
- Tools discovered: `inspect_archive`, `validate_archive`

## 2. Tool calls (traceable)

| # | Tool | MCP status | isError | CLI exit code | CLI duration (ms) | Command |
|---|------|-----------|---------|---------------|-------------------|---------|
| 1 | `inspect_archive` | `ok` | false | `0` | 4 | `/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/_build/native/release/build/cmd/moon-warc/moon-warc.exe inspect /root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz --json` |
| 2 | `validate_archive` | `valid` | false | `0` | 4 | `/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/_build/native/release/build/cmd/moon-warc/moon-warc.exe validate /root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz --json --strict` |

### 2.1 inspect_archive provenance

- Engine: `moon-warc` version `0.8.7` (mode: `binary`)
- Archive ID: `sha256:9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5`
- Archive path: `/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz`
- Archive SHA-256: `9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5`
- Archive size: 56115 bytes
- CLI exit code: `0`
- CLI duration: 4 ms; total tool duration: 9 ms
- Started: 2026-12-24T15:58:58.117Z; finished: 2026-12-24T15:58:58.127Z
- Client: `moon-warc-demo-agent` 0.1.0; protocol: `2025-11-25`; request id: `2`
- Server version: `0.1.0`

Command:

```bash
/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/_build/native/release/build/cmd/moon-warc/moon-warc.exe inspect /root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz --json
```

### 2.2 validate_archive provenance

- Engine: `moon-warc` version `0.8.7` (mode: `binary`)
- Archive ID: `sha256:9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5`
- Archive path: `/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz`
- Archive SHA-256: `9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5`
- Archive size: 56115 bytes
- CLI exit code: `0`
- CLI duration: 4 ms; total tool duration: 4 ms
- Started: 2026-12-24T15:58:58.131Z; finished: 2026-12-24T15:58:58.135Z
- Client: `moon-warc-demo-agent` 0.1.0; protocol: `2025-11-25`; request id: `3`
- Server version: `0.1.0`

Command:

```bash
/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/_build/native/release/build/cmd/moon-warc/moon-warc.exe validate /root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz --json --strict
```

## 3. Inspect summary

- Format: `wacz`
- Records: 5
- Record types: warcinfo=1, response=3, resource=1
- Offsets: first=0, last=3564, total_record_bytes=53086, total_payload_bytes=52877, min_record_length=324, max_record_length=49522
- WACZ version: `1.1.1`; title: moon-warc v0.8.7 HTTP 206 Time Machine
- WACZ entries: 5; resources: 3; pages: 3; CDXJ entries: 4; range-verified records: 4
- Archive paths: `archive/timemachine-2026.warc.gz`
- Index paths: `indexes/index.cdx`
- Datapackage digest: `{"path":"datapackage.json","hash":"sha256:8f03cd73d41d796a84fc97155cd1eb6b2562c609f3ddc38f66e85d041a00cfb0"}`

## 4. Validate summary

- Valid: `true`; mode: `strict`
- Records: 5; errors: 0; warnings: 0
- WACZ verified: `true` (version `1.1.1`)
- Diagnostics: none

## 5. Verdict

PASS — `inspect_archive` summarized the archive (wacz, 5 records) and `validate_archive` confirmed it is valid in `strict` mode with 0 errors and 0 warnings. The archive is identified by `sha256:9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5` and was processed by `moon-warc` 0.8.7 (exit code 0 / 0).

## Appendix A — Raw structured result: inspect_archive

```json
{
  "status": "ok",
  "tool": "inspect_archive",
  "data": {
    "file": "/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz",
    "format": "wacz",
    "size_bytes": 56115,
    "records": 5,
    "types": {
      "warcinfo": 1,
      "response": 3,
      "resource": 1
    },
    "offsets": {
      "first": 0,
      "last": 3564,
      "total_record_bytes": 53086,
      "total_payload_bytes": 52877,
      "min_record_length": 324,
      "max_record_length": 49522
    },
    "wacz": {
      "wacz_version": "1.1.1",
      "title": "moon-warc v0.8.7 HTTP 206 Time Machine",
      "entry_count": 5,
      "resource_count": 3,
      "page_count": 3,
      "cdxj_entry_count": 4,
      "range_verified_records": 4,
      "archive_paths": [
        "archive/timemachine-2026.warc.gz"
      ],
      "index_paths": [
        "indexes/index.cdx"
      ],
      "datapackage_digest": "{\"path\":\"datapackage.json\",\"hash\":\"sha256:8f03cd73d41d796a84fc97155cd1eb6b2562c609f3ddc38f66e85d041a00cfb0\"}"
    }
  },
  "artifacts": [
    {
      "kind": "archive",
      "path": "/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz",
      "format": "wacz",
      "size_bytes": 56115,
      "sha256": "9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5",
      "archive_id": "sha256:9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5"
    }
  ],
  "warnings": [],
  "errors": [],
  "provenance": {
    "engine": "moon-warc",
    "engine_version": "0.8.7",
    "engine_mode": "binary",
    "command": [
      "/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/_build/native/release/build/cmd/moon-warc/moon-warc.exe",
      "inspect",
      "/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz",
      "--json"
    ],
    "cwd": "/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike",
    "exit_code": 0,
    "signal": null,
    "duration_ms": 9,
    "cli_duration_ms": 4,
    "started_at": "2026-12-24T15:58:58.117Z",
    "finished_at": "2026-12-24T15:58:58.127Z",
    "archive_id": "sha256:9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5",
    "archive_path": "/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz",
    "archive_sha256": "9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5",
    "archive_size_bytes": 56115,
    "server_version": "0.1.0",
    "client_name": "moon-warc-demo-agent",
    "client_version": "0.1.0",
    "protocol_version": "2025-11-25",
    "request_id": "2"
  }
}
```

## Appendix B — Raw structured result: validate_archive

```json
{
  "status": "valid",
  "tool": "validate_archive",
  "data": {
    "file": "/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz",
    "format": "wacz",
    "mode": "strict",
    "valid": true,
    "record_count": 5,
    "error_count": 0,
    "warning_count": 0,
    "diagnostics": [],
    "wacz_verified": true,
    "wacz_version": "1.1.1"
  },
  "artifacts": [
    {
      "kind": "archive",
      "path": "/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz",
      "format": "wacz",
      "size_bytes": 56115,
      "sha256": "9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5",
      "archive_id": "sha256:9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5"
    }
  ],
  "warnings": [],
  "errors": [],
  "provenance": {
    "engine": "moon-warc",
    "engine_version": "0.8.7",
    "engine_mode": "binary",
    "command": [
      "/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/_build/native/release/build/cmd/moon-warc/moon-warc.exe",
      "validate",
      "/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz",
      "--json",
      "--strict"
    ],
    "cwd": "/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike",
    "exit_code": 0,
    "signal": null,
    "duration_ms": 4,
    "cli_duration_ms": 4,
    "started_at": "2026-12-24T15:58:58.131Z",
    "finished_at": "2026-12-24T15:58:58.135Z",
    "archive_id": "sha256:9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5",
    "archive_path": "/root/.capy/worktrees/jam_01MAMADP4NYDE3ZMDMTP9856VM/mcp-spike/docs/sample-timemachine.wacz",
    "archive_sha256": "9f37ee24efeca81029e838fb9fbf6e14839df0eba1e88162aacf980a502389b5",
    "archive_size_bytes": 56115,
    "server_version": "0.1.0",
    "client_name": "moon-warc-demo-agent",
    "client_version": "0.1.0",
    "protocol_version": "2025-11-25",
    "request_id": "3"
  }
}
```
