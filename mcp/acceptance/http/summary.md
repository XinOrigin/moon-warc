# MCP v0.9 Acceptance Summary

- Generated: 2026-12-25T10:09:50.418Z
- Transport: http
- Server commit: 39539c0
- CLI version: 0.9.0
- Node: v24.24.0
- Protocol: requested 2026-07-28, negotiated 2025-11-25
- Tools: 12/12 available; missing: none
- Tasks: 30 passed, 0 failed, 0 pending (30/30 (100%) overall; 30/30 (100%) of runnable)
- Adaptations: register_archive path sources adapted to HTTPS fixture server (https://127.0.0.1:34889) via MOON_WARC_TEST_ALLOW_ORIGIN and NODE_EXTRA_CA_CERTS

## Workflows

| Workflow | Status | Passed | Failed | Pending | Total |
| --- | --- | --- | --- | --- | --- |
| Archive Audit | passed | 10 | 0 | 0 | 10 |
| Archive-to-Corpus | passed | 10 | 0 | 0 | 10 |
| Historical Change Analysis | passed | 10 | 0 | 0 | 10 |

## Tasks

| ID | Workflow | Status | Duration (ms) | Note |
| --- | --- | --- | --- | --- |
| [A01](tasks/A01.json) | archive-audit | passed | 142 | adapted fixture |
| [A02](tasks/A02.json) | archive-audit | passed | 106 | adapted fixture |
| [A03](tasks/A03.json) | archive-audit | passed | 27 | adapted fixture |
| [A04](tasks/A04.json) | archive-audit | passed | 185 | adapted fixture |
| [A05](tasks/A05.json) | archive-audit | passed | 99 | adapted fixture |
| [A06](tasks/A06.json) | archive-audit | passed | 73 | adapted fixture |
| [A07](tasks/A07.json) | archive-audit | passed | 77 | adapted fixture |
| [A08](tasks/A08.json) | archive-audit | passed | 22 | adapted fixture |
| [A09](tasks/A09.json) | archive-audit | passed | 98 | adapted fixture |
| [A10](tasks/A10.json) | archive-audit | passed | 2620 | adapted fixture |
| [C01](tasks/C01.json) | archive-to-corpus | passed | 273 | adapted fixture |
| [C02](tasks/C02.json) | archive-to-corpus | passed | 221 | adapted fixture |
| [C03](tasks/C03.json) | archive-to-corpus | passed | 433 | adapted fixture |
| [C04](tasks/C04.json) | archive-to-corpus | passed | 455 | adapted fixture |
| [C05](tasks/C05.json) | archive-to-corpus | passed | 271 | adapted fixture |
| [C06](tasks/C06.json) | archive-to-corpus | passed | 426 | adapted fixture |
| [C07](tasks/C07.json) | archive-to-corpus | passed | 636 | adapted fixture |
| [C08](tasks/C08.json) | archive-to-corpus | passed | 437 | adapted fixture |
| [C09](tasks/C09.json) | archive-to-corpus | passed | 1009 | adapted fixture |
| [C10](tasks/C10.json) | archive-to-corpus | passed | 394 | adapted fixture |
| [H01](tasks/H01.json) | historical-change-analysis | passed | 95 | adapted fixture |
| [H02](tasks/H02.json) | historical-change-analysis | passed | 28 | adapted fixture |
| [H03](tasks/H03.json) | historical-change-analysis | passed | 13 | adapted fixture |
| [H04](tasks/H04.json) | historical-change-analysis | passed | 111 | adapted fixture |
| [H05](tasks/H05.json) | historical-change-analysis | passed | 61 | adapted fixture |
| [H06](tasks/H06.json) | historical-change-analysis | passed | 100 | adapted fixture |
| [H07](tasks/H07.json) | historical-change-analysis | passed | 111 | adapted fixture |
| [H08](tasks/H08.json) | historical-change-analysis | passed | 172 | adapted fixture |
| [H09](tasks/H09.json) | historical-change-analysis | passed | 211 | adapted fixture |
| [H10](tasks/H10.json) | historical-change-analysis | passed | 1250 | adapted fixture |

## Commands

```bash
cd mcp && npm ci && npm run build
cd .. && moon build cmd/moon-warc --target native --release
node mcp/acceptance/runner.mjs --transport http --server-dir <server-checkout>
```
