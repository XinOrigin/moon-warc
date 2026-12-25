# MCP v0.9 Acceptance Summary

- Generated: 2026-12-25T13:18:18.019Z
- Transport: stdio
- Server commit: a08b55d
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
| [A01](tasks/A01.json) | archive-audit | passed | 52 |  |
| [A02](tasks/A02.json) | archive-audit | passed | 90 |  |
| [A03](tasks/A03.json) | archive-audit | passed | 42 |  |
| [A04](tasks/A04.json) | archive-audit | passed | 88 |  |
| [A05](tasks/A05.json) | archive-audit | passed | 94 |  |
| [A06](tasks/A06.json) | archive-audit | passed | 22 |  |
| [A07](tasks/A07.json) | archive-audit | passed | 25 |  |
| [A08](tasks/A08.json) | archive-audit | passed | 12 |  |
| [A09](tasks/A09.json) | archive-audit | passed | 29 |  |
| [A10](tasks/A10.json) | archive-audit | passed | 2140 | adapted fixture |
| [C01](tasks/C01.json) | archive-to-corpus | passed | 164 |  |
| [C02](tasks/C02.json) | archive-to-corpus | passed | 161 |  |
| [C03](tasks/C03.json) | archive-to-corpus | passed | 313 |  |
| [C04](tasks/C04.json) | archive-to-corpus | passed | 365 |  |
| [C05](tasks/C05.json) | archive-to-corpus | passed | 159 |  |
| [C06](tasks/C06.json) | archive-to-corpus | passed | 313 |  |
| [C07](tasks/C07.json) | archive-to-corpus | passed | 462 |  |
| [C08](tasks/C08.json) | archive-to-corpus | passed | 311 |  |
| [C09](tasks/C09.json) | archive-to-corpus | passed | 620 |  |
| [C10](tasks/C10.json) | archive-to-corpus | passed | 318 |  |
| [H01](tasks/H01.json) | historical-change-analysis | passed | 13 |  |
| [H02](tasks/H02.json) | historical-change-analysis | passed | 9 |  |
| [H03](tasks/H03.json) | historical-change-analysis | passed | 5 |  |
| [H04](tasks/H04.json) | historical-change-analysis | passed | 12 |  |
| [H05](tasks/H05.json) | historical-change-analysis | passed | 8 |  |
| [H06](tasks/H06.json) | historical-change-analysis | passed | 12 |  |
| [H07](tasks/H07.json) | historical-change-analysis | passed | 10 |  |
| [H08](tasks/H08.json) | historical-change-analysis | passed | 18 |  |
| [H09](tasks/H09.json) | historical-change-analysis | passed | 17 |  |
| [H10](tasks/H10.json) | historical-change-analysis | passed | 359 |  |

## Commands

```bash
cd mcp && npm ci && npm run build
cd .. && moon build cmd/moon-warc --target native --release
node mcp/acceptance/runner.mjs --transport stdio --server-dir <server-checkout>
```
