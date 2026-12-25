# MCP v0.9 Acceptance Summary

- Generated: 2026-12-25T08:52:54.883Z
- Transport: stdio
- Server commit: 9085f16
- CLI version: 0.8.8
- Node: v24.24.0
- Protocol: requested 2026-07-28, negotiated 2025-11-25
- Tools: 12/12 available; missing: none
- Tasks: 29 passed, 1 failed, 0 pending (29/30 (96.7%) overall; 29/30 (96.7%) of runnable)

## Workflows

| Workflow | Status | Passed | Failed | Pending | Total |
| --- | --- | --- | --- | --- | --- |
| Archive Audit | passed | 10 | 0 | 0 | 10 |
| Archive-to-Corpus | failed | 9 | 1 | 0 | 10 |
| Historical Change Analysis | passed | 10 | 0 | 0 | 10 |

## Tasks

| ID | Workflow | Status | Duration (ms) | Note |
| --- | --- | --- | --- | --- |
| [A01](tasks/A01.json) | archive-audit | passed | 31 |  |
| [A02](tasks/A02.json) | archive-audit | passed | 14 |  |
| [A03](tasks/A03.json) | archive-audit | passed | 8 |  |
| [A04](tasks/A04.json) | archive-audit | passed | 18 |  |
| [A05](tasks/A05.json) | archive-audit | passed | 11 |  |
| [A06](tasks/A06.json) | archive-audit | passed | 7 |  |
| [A07](tasks/A07.json) | archive-audit | passed | 8 |  |
| [A08](tasks/A08.json) | archive-audit | passed | 7 |  |
| [A09](tasks/A09.json) | archive-audit | passed | 21 |  |
| [A10](tasks/A10.json) | archive-audit | passed | 1018 | adapted fixture |
| [C01](tasks/C01.json) | archive-to-corpus | passed | 161 |  |
| [C02](tasks/C02.json) | archive-to-corpus | passed | 157 |  |
| [C03](tasks/C03.json) | archive-to-corpus | passed | 311 |  |
| [C04](tasks/C04.json) | archive-to-corpus | passed | 314 |  |
| [C05](tasks/C05.json) | archive-to-corpus | passed | 156 |  |
| [C06](tasks/C06.json) | archive-to-corpus | passed | 311 |  |
| [C07](tasks/C07.json) | archive-to-corpus | passed | 464 |  |
| [C08](tasks/C08.json) | archive-to-corpus | passed | 313 |  |
| [C09](tasks/C09.json) | archive-to-corpus | passed | 529 |  |
| [C10](tasks/C10.json) | archive-to-corpus | failed | 321 | assertion resume.result.job_id eq "$async.job.job_id": actual=undefined; assertion resume.result.attempt gte 2: actual=undefined; assertion resume.result.state eq "succeeded": actual=undefined; assertion resume.result.artifacts length_eq 1: actual=undefined; assertion retry.result.job_id eq "$async.job.job_id": actual=undefined |
| [H01](tasks/H01.json) | historical-change-analysis | passed | 15 |  |
| [H02](tasks/H02.json) | historical-change-analysis | passed | 6 |  |
| [H03](tasks/H03.json) | historical-change-analysis | passed | 6 |  |
| [H04](tasks/H04.json) | historical-change-analysis | passed | 13 |  |
| [H05](tasks/H05.json) | historical-change-analysis | passed | 8 |  |
| [H06](tasks/H06.json) | historical-change-analysis | passed | 14 |  |
| [H07](tasks/H07.json) | historical-change-analysis | passed | 10 |  |
| [H08](tasks/H08.json) | historical-change-analysis | passed | 18 |  |
| [H09](tasks/H09.json) | historical-change-analysis | passed | 18 |  |
| [H10](tasks/H10.json) | historical-change-analysis | passed | 383 |  |

## Failures

- C10: assertion resume.result.job_id eq "$async.job.job_id": actual=undefined; assertion resume.result.attempt gte 2: actual=undefined; assertion resume.result.state eq "succeeded": actual=undefined; assertion resume.result.artifacts length_eq 1: actual=undefined; assertion retry.result.job_id eq "$async.job.job_id": actual=undefined

## Commands

```bash
cd mcp && npm ci && npm run build
cd .. && moon build cmd/moon-warc --target native --release
node mcp/acceptance/runner.mjs --transport stdio --server-dir <server-checkout>
```
