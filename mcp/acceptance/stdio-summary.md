# MCP v0.9 Acceptance Summary

- Generated: 2026-12-25T13:21:35.713Z
- Transport: stdio
- Server commit: 1972b8b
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
| [A01](tasks/A01.json) | archive-audit | passed | 43 |  |
| [A02](tasks/A02.json) | archive-audit | passed | 16 |  |
| [A03](tasks/A03.json) | archive-audit | passed | 12 |  |
| [A04](tasks/A04.json) | archive-audit | passed | 37 |  |
| [A05](tasks/A05.json) | archive-audit | passed | 10 |  |
| [A06](tasks/A06.json) | archive-audit | passed | 8 |  |
| [A07](tasks/A07.json) | archive-audit | passed | 6 |  |
| [A08](tasks/A08.json) | archive-audit | passed | 6 |  |
| [A09](tasks/A09.json) | archive-audit | passed | 13 |  |
| [A10](tasks/A10.json) | archive-audit | passed | 1049 | adapted fixture |
| [C01](tasks/C01.json) | archive-to-corpus | passed | 161 |  |
| [C02](tasks/C02.json) | archive-to-corpus | passed | 159 |  |
| [C03](tasks/C03.json) | archive-to-corpus | passed | 312 |  |
| [C04](tasks/C04.json) | archive-to-corpus | passed | 311 |  |
| [C05](tasks/C05.json) | archive-to-corpus | passed | 159 |  |
| [C06](tasks/C06.json) | archive-to-corpus | passed | 312 |  |
| [C07](tasks/C07.json) | archive-to-corpus | passed | 463 |  |
| [C08](tasks/C08.json) | archive-to-corpus | passed | 315 |  |
| [C09](tasks/C09.json) | archive-to-corpus | passed | 528 |  |
| [C10](tasks/C10.json) | archive-to-corpus | passed | 316 |  |
| [H01](tasks/H01.json) | historical-change-analysis | passed | 12 |  |
| [H02](tasks/H02.json) | historical-change-analysis | passed | 8 |  |
| [H03](tasks/H03.json) | historical-change-analysis | passed | 5 |  |
| [H04](tasks/H04.json) | historical-change-analysis | passed | 11 |  |
| [H05](tasks/H05.json) | historical-change-analysis | passed | 8 |  |
| [H06](tasks/H06.json) | historical-change-analysis | passed | 10 |  |
| [H07](tasks/H07.json) | historical-change-analysis | passed | 9 |  |
| [H08](tasks/H08.json) | historical-change-analysis | passed | 34 |  |
| [H09](tasks/H09.json) | historical-change-analysis | passed | 14 |  |
| [H10](tasks/H10.json) | historical-change-analysis | passed | 336 |  |

## Commands

```bash
cd mcp && npm ci && npm run build
cd .. && moon build cmd/moon-warc --target native --release
node mcp/acceptance/runner.mjs --transport stdio --server-dir <server-checkout>
```
