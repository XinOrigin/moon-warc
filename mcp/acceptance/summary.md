# MCP v0.9 Acceptance Summary

- Generated: 2026-12-24T19:53:06.433Z
- Transport: stdio
- Server commit: 48c366c
- CLI version: 0.8.8
- Node: v22.12.0
- Protocol: requested 2026-07-28, negotiated 2025-11-25
- Tools: 6/12 available; missing: extract_content, analyze_corpus_quality, deduplicate_corpus, export_dataset, get_job_status, cancel_job
- Tasks: 19 passed, 0 failed, 11 pending (19/30 (63.3%) overall; 19/19 (100%) of runnable)

## Workflows

| Workflow | Status | Passed | Failed | Pending | Total |
| --- | --- | --- | --- | --- | --- |
| Archive Audit | pending | 9 | 0 | 1 | 10 |
| Archive-to-Corpus | pending | 0 | 0 | 10 | 10 |
| Historical Change Analysis | passed | 10 | 0 | 0 | 10 |

## Tasks

| ID | Workflow | Status | Duration (ms) | Note |
| --- | --- | --- | --- | --- |
| [A01](tasks/A01.json) | archive-audit | passed | 329 |  |
| [A02](tasks/A02.json) | archive-audit | passed | 178 |  |
| [A03](tasks/A03.json) | archive-audit | passed | 92 |  |
| [A04](tasks/A04.json) | archive-audit | passed | 216 |  |
| [A05](tasks/A05.json) | archive-audit | passed | 195 |  |
| [A06](tasks/A06.json) | archive-audit | passed | 61 |  |
| [A07](tasks/A07.json) | archive-audit | passed | 49 |  |
| [A08](tasks/A08.json) | archive-audit | passed | 9 |  |
| [A09](tasks/A09.json) | archive-audit | pending | 0 | missing_tools: get_job_status |
| [A10](tasks/A10.json) | archive-audit | passed | 3755 | adapted fixture |
| [C01](tasks/C01.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content |
| [C02](tasks/C02.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content |
| [C03](tasks/C03.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content |
| [C04](tasks/C04.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content, analyze_corpus_quality |
| [C05](tasks/C05.json) | archive-to-corpus | pending | 0 | missing_tools: analyze_corpus_quality |
| [C06](tasks/C06.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content, deduplicate_corpus |
| [C07](tasks/C07.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content, deduplicate_corpus |
| [C08](tasks/C08.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content, export_dataset |
| [C09](tasks/C09.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content, export_dataset |
| [C10](tasks/C10.json) | archive-to-corpus | pending | 0 | missing_tools: extract_content, get_job_status, cancel_job |
| [H01](tasks/H01.json) | historical-change-analysis | passed | 93 |  |
| [H02](tasks/H02.json) | historical-change-analysis | passed | 15 |  |
| [H03](tasks/H03.json) | historical-change-analysis | passed | 8 |  |
| [H04](tasks/H04.json) | historical-change-analysis | passed | 165 |  |
| [H05](tasks/H05.json) | historical-change-analysis | passed | 64 |  |
| [H06](tasks/H06.json) | historical-change-analysis | passed | 123 |  |
| [H07](tasks/H07.json) | historical-change-analysis | passed | 122 |  |
| [H08](tasks/H08.json) | historical-change-analysis | passed | 154 |  |
| [H09](tasks/H09.json) | historical-change-analysis | passed | 302 |  |
| [H10](tasks/H10.json) | historical-change-analysis | passed | 612 |  |

## Pending

- A09: missing_tools: get_job_status
- C01: missing_tools: extract_content
- C02: missing_tools: extract_content
- C03: missing_tools: extract_content
- C04: missing_tools: extract_content, analyze_corpus_quality
- C05: missing_tools: analyze_corpus_quality
- C06: missing_tools: extract_content, deduplicate_corpus
- C07: missing_tools: extract_content, deduplicate_corpus
- C08: missing_tools: extract_content, export_dataset
- C09: missing_tools: extract_content, export_dataset
- C10: missing_tools: extract_content, get_job_status, cancel_job

## Commands

```bash
cd mcp && npm ci && npm run build
cd .. && moon build cmd/moon-warc --target native --release
node mcp/acceptance/runner.mjs --transport stdio --server-dir <server-checkout>
```
