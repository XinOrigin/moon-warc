# MCP v0.9 Acceptance Summary

- Generated: 2026-12-25T17:05:31.459Z
- Transport: stdio
- Server commit: d73316b
- CLI version: 0.9.0
- Node: v24.24.0
- Protocol: requested 2026-07-28, negotiated 2025-11-25
- Tools: 12/12 available; missing: none
- Tasks: 30 passed, 0 failed, 0 pending (30/30 (100%) overall; 30/30 (100%) of runnable)

## Workflows

| Workflow | Status | Passed | Failed | Pending | Total |
| --- | --- | --- | --- | --- | --- |
| Archive Audit | passed | 10 | 0 | 0 | 10 |
| Archive-to-Corpus | passed | 10 | 0 | 0 | 10 |
| Historical Change Analysis | passed | 10 | 0 | 0 | 10 |

## Tasks

| ID | Workflow | Status | Duration (ms) | Note |
| --- | --- | --- | --- | --- |
| [A01](tasks/A01.json) | archive-audit | passed | 34 |  |
| [A02](tasks/A02.json) | archive-audit | passed | 15 |  |
| [A03](tasks/A03.json) | archive-audit | passed | 9 |  |
| [A04](tasks/A04.json) | archive-audit | passed | 19 |  |
| [A05](tasks/A05.json) | archive-audit | passed | 15 |  |
| [A06](tasks/A06.json) | archive-audit | passed | 9 |  |
| [A07](tasks/A07.json) | archive-audit | passed | 7 |  |
| [A08](tasks/A08.json) | archive-audit | passed | 6 |  |
| [A09](tasks/A09.json) | archive-audit | passed | 15 |  |
| [A10](tasks/A10.json) | archive-audit | passed | 1090 | adapted fixture |
| [C01](tasks/C01.json) | archive-to-corpus | passed | 158 |  |
| [C02](tasks/C02.json) | archive-to-corpus | passed | 159 |  |
| [C03](tasks/C03.json) | archive-to-corpus | passed | 307 |  |
| [C04](tasks/C04.json) | archive-to-corpus | passed | 309 |  |
| [C05](tasks/C05.json) | archive-to-corpus | passed | 157 |  |
| [C06](tasks/C06.json) | archive-to-corpus | passed | 309 |  |
| [C07](tasks/C07.json) | archive-to-corpus | passed | 462 |  |
| [C08](tasks/C08.json) | archive-to-corpus | passed | 316 |  |
| [C09](tasks/C09.json) | archive-to-corpus | passed | 520 |  |
| [C10](tasks/C10.json) | archive-to-corpus | passed | 316 |  |
| [H01](tasks/H01.json) | historical-change-analysis | passed | 21 |  |
| [H02](tasks/H02.json) | historical-change-analysis | passed | 5 |  |
| [H03](tasks/H03.json) | historical-change-analysis | passed | 4 |  |
| [H04](tasks/H04.json) | historical-change-analysis | passed | 12 |  |
| [H05](tasks/H05.json) | historical-change-analysis | passed | 7 |  |
| [H06](tasks/H06.json) | historical-change-analysis | passed | 10 |  |
| [H07](tasks/H07.json) | historical-change-analysis | passed | 11 |  |
| [H08](tasks/H08.json) | historical-change-analysis | passed | 17 |  |
| [H09](tasks/H09.json) | historical-change-analysis | passed | 17 |  |
| [H10](tasks/H10.json) | historical-change-analysis | passed | 395 |  |

## Commands

```bash
cd mcp && npm ci && npm run build
cd .. && moon build cmd/moon-warc --target native --release
node mcp/acceptance/runner.mjs --transport stdio --server-dir <server-checkout>
```
