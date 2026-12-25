# MCP v0.9 Acceptance Summary

- Generated: 2026-12-25T08:52:37.832Z
- Transport: stdio
- Server commit: f5fd9c1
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
| [A01](tasks/A01.json) | archive-audit | passed | 40 |  |
| [A02](tasks/A02.json) | archive-audit | passed | 25 |  |
| [A03](tasks/A03.json) | archive-audit | passed | 10 |  |
| [A04](tasks/A04.json) | archive-audit | passed | 22 |  |
| [A05](tasks/A05.json) | archive-audit | passed | 13 |  |
| [A06](tasks/A06.json) | archive-audit | passed | 9 |  |
| [A07](tasks/A07.json) | archive-audit | passed | 8 |  |
| [A08](tasks/A08.json) | archive-audit | passed | 6 |  |
| [A09](tasks/A09.json) | archive-audit | passed | 17 |  |
| [A10](tasks/A10.json) | archive-audit | passed | 1090 | adapted fixture |
| [C01](tasks/C01.json) | archive-to-corpus | passed | 161 |  |
| [C02](tasks/C02.json) | archive-to-corpus | passed | 158 |  |
| [C03](tasks/C03.json) | archive-to-corpus | passed | 311 |  |
| [C04](tasks/C04.json) | archive-to-corpus | passed | 317 |  |
| [C05](tasks/C05.json) | archive-to-corpus | passed | 157 |  |
| [C06](tasks/C06.json) | archive-to-corpus | passed | 309 |  |
| [C07](tasks/C07.json) | archive-to-corpus | passed | 463 |  |
| [C08](tasks/C08.json) | archive-to-corpus | passed | 311 |  |
| [C09](tasks/C09.json) | archive-to-corpus | passed | 532 |  |
| [C10](tasks/C10.json) | archive-to-corpus | failed | 318 | assertion resume.result.job_id eq "$async.job.job_id": actual=undefined; assertion resume.result.attempt gte 2: actual=undefined; assertion resume.result.state eq "succeeded": actual=undefined; assertion resume.result.artifacts length_eq 1: actual=undefined; assertion retry.result.job_id eq "$async.job.job_id": actual=undefined |
| [H01](tasks/H01.json) | historical-change-analysis | passed | 13 |  |
| [H02](tasks/H02.json) | historical-change-analysis | passed | 6 |  |
| [H03](tasks/H03.json) | historical-change-analysis | passed | 5 |  |
| [H04](tasks/H04.json) | historical-change-analysis | passed | 21 |  |
| [H05](tasks/H05.json) | historical-change-analysis | passed | 13 |  |
| [H06](tasks/H06.json) | historical-change-analysis | passed | 15 |  |
| [H07](tasks/H07.json) | historical-change-analysis | passed | 13 |  |
| [H08](tasks/H08.json) | historical-change-analysis | passed | 26 |  |
| [H09](tasks/H09.json) | historical-change-analysis | passed | 21 |  |
| [H10](tasks/H10.json) | historical-change-analysis | passed | 533 |  |

## Failures

- C10: assertion resume.result.job_id eq "$async.job.job_id": actual=undefined; assertion resume.result.attempt gte 2: actual=undefined; assertion resume.result.state eq "succeeded": actual=undefined; assertion resume.result.artifacts length_eq 1: actual=undefined; assertion retry.result.job_id eq "$async.job.job_id": actual=undefined

## Commands

```bash
cd mcp && npm ci && npm run build
cd .. && moon build cmd/moon-warc --target native --release
node mcp/acceptance/runner.mjs --transport stdio --server-dir <server-checkout>
```
